;; Payment Processing Coordinator
;; Coordinates payment processing, billing cycles, failure handling, and refunds

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-PAYMENT-NOT-FOUND (err u201))
(define-constant ERR-INVALID-AMOUNT (err u202))
(define-constant ERR-INVALID-METHOD (err u203))
(define-constant ERR-PAYMENT-FAILED (err u204))
(define-constant ERR-INSUFFICIENT-BALANCE (err u205))
(define-constant ERR-REFUND-EXPIRED (err u206))
(define-constant ERR-ALREADY-REFUNDED (err u207))
(define-constant ERR-CURRENCY-NOT-SUPPORTED (err u208))
(define-constant ERR-FRAUD-DETECTED (err u209))

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Payment method constants
(define-constant METHOD-CREDIT-CARD "credit-card")
(define-constant METHOD-BANK-TRANSFER "bank-transfer")
(define-constant METHOD-CRYPTO "crypto")
(define-constant METHOD-PAYPAL "paypal")

;; Payment status constants
(define-constant STATUS-PENDING "pending")
(define-constant STATUS-COMPLETED "completed")
(define-constant STATUS-FAILED "failed")
(define-constant STATUS-REFUNDED "refunded")
(define-constant STATUS-DISPUTED "disputed")

;; Currency constants
(define-constant CURRENCY-USD "USD")
(define-constant CURRENCY-EUR "EUR")
(define-constant CURRENCY-BTC "BTC")
(define-constant CURRENCY-STX "STX")

;; Data structures
(define-map payments
    { payment-id: uint }
    {
        customer: principal,
        amount: uint,
        currency: (string-ascii 10),
        method: (string-ascii 20),
        status: (string-ascii 15),
        reference: (string-ascii 50),
        timestamp: uint,
        retry-count: uint,
        fraud-score: uint,
        processor-fee: uint,
        gateway-response: (string-ascii 100)
    }
)

(define-map payment-methods
    { customer: principal, method-id: uint }
    {
        method-type: (string-ascii 20),
        is-primary: bool,
        is-active: bool,
        last-used: uint,
        failure-count: uint,
        success-rate: uint,
        currency-support: (string-ascii 50)
    }
)

(define-map billing-schedules
    { customer: principal }
    {
        next-billing: uint,
        billing-cycle: uint,
        retry-schedule: uint,
        preferred-method: uint,
        grace-period: uint,
        dunning-level: uint
    }
)

(define-map refunds
    { refund-id: uint }
    {
        original-payment: uint,
        customer: principal,
        amount: uint,
        reason: (string-ascii 100),
        status: (string-ascii 15),
        processed-at: uint,
        processor-fee: uint
    }
)

(define-map fraud-indicators
    { customer: principal }
    {
        risk-score: uint,
        velocity-score: uint,
        device-fingerprint: (string-ascii 100),
        geo-risk: uint,
        blacklist-matches: uint,
        verification-level: uint
    }
)

(define-map processor-config
    { processor: (string-ascii 20) }
    {
        is-active: bool,
        fee-percentage: uint,
        fee-fixed: uint,
        supported-currencies: (string-ascii 100),
        supported-methods: (string-ascii 100),
        max-amount: uint
    }
)

;; Data variables
(define-data-var payment-counter uint u0)
(define-data-var refund-counter uint u0)
(define-data-var total-processed uint u0)
(define-data-var total-fees uint u0)
(define-data-var success-rate uint u100)
(define-data-var fraud-threshold uint u75)

;; Initialize payment processors
(map-set processor-config
    { processor: "stripe" }
    {
        is-active: true,
        fee-percentage: u290, ;; 2.9%
        fee-fixed: u30,      ;; $0.30
        supported-currencies: "USD,EUR,GBP",
        supported-methods: "credit-card,bank-transfer",
        max-amount: u1000000 ;; $10,000
    }
)

(map-set processor-config
    { processor: "coinbase" }
    {
        is-active: true,
        fee-percentage: u100, ;; 1%
        fee-fixed: u0,
        supported-currencies: "BTC,STX,ETH",
        supported-methods: "crypto",
        max-amount: u10000000 ;; $100,000 equivalent
    }
)

;; Private functions
(define-private (is-valid-payment-method (method (string-ascii 20)))
    (or (is-eq method METHOD-CREDIT-CARD)
        (or (is-eq method METHOD-BANK-TRANSFER)
            (or (is-eq method METHOD-CRYPTO)
                (is-eq method METHOD-PAYPAL))))
)

(define-private (is-valid-currency (currency (string-ascii 10)))
    (or (is-eq currency CURRENCY-USD)
        (or (is-eq currency CURRENCY-EUR)
            (or (is-eq currency CURRENCY-BTC)
                (is-eq currency CURRENCY-STX))))
)

(define-private (calculate-fraud-score (customer principal) (amount uint) (method (string-ascii 20)))
    (let (
        (existing-fraud (default-to
            { risk-score: u0, velocity-score: u0, device-fingerprint: "", geo-risk: u0, blacklist-matches: u0, verification-level: u0 }
            (map-get? fraud-indicators { customer: customer })))
        (amount-risk (if (> amount u100000) u20 (if (> amount u10000) u10 u0)))
        (method-risk (if (is-eq method METHOD-CRYPTO) u5 u0))
        (velocity-risk (get velocity-score existing-fraud))
    )
        (+ amount-risk method-risk velocity-risk (get blacklist-matches existing-fraud))
    )
)

(define-private (calculate-processing-fee (amount uint) (method (string-ascii 20)) (currency (string-ascii 10)))
    (let (
        (processor (if (is-eq method METHOD-CRYPTO) "coinbase" "stripe"))
        (config (unwrap! (map-get? processor-config { processor: processor }) u0))
        (percentage-fee (/ (* amount (get fee-percentage config)) u10000))
        (fixed-fee (get fee-fixed config))
    )
        (+ percentage-fee fixed-fee)
    )
)

(define-private (update-payment-method-stats (customer principal) (method-id uint) (success bool))
    (let (
        (method-data (unwrap! (map-get? payment-methods { customer: customer, method-id: method-id }) false))
        (new-failure-count (if success (get failure-count method-data) (+ (get failure-count method-data) u1)))
        (total-attempts (+ new-failure-count u1))
        (success-count (if success u1 u0))
        (new-success-rate (/ (* success-count u100) total-attempts))
    )
        (map-set payment-methods
            { customer: customer, method-id: method-id }
            (merge method-data {
                last-used: block-height,
                failure-count: new-failure-count,
                success-rate: new-success-rate
            })
        )
        true
    )
)

(define-private (should-retry-payment (retry-count uint) (failure-reason (string-ascii 100)))
    (and 
        (< retry-count u3)
        (not (is-eq failure-reason "insufficient-funds"))
        (not (is-eq failure-reason "fraud-detected"))
        (not (is-eq failure-reason "card-blocked"))
    )
)

(define-private (get-retry-delay (retry-count uint))
    (if (is-eq retry-count u1) u1440  ;; 1 day in minutes
        (if (is-eq retry-count u2) u4320  ;; 3 days
            u10080))  ;; 7 days
)

;; Public functions
(define-public (process-payment (customer principal) (amount uint) (currency (string-ascii 10)) (method (string-ascii 20)) (reference (string-ascii 50)))
    (let (
        (payment-id (+ (var-get payment-counter) u1))
        (fraud-score (calculate-fraud-score customer amount method))
        (processing-fee (calculate-processing-fee amount method currency))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (> amount u0) ERR-INVALID-AMOUNT)
        (asserts! (is-valid-payment-method method) ERR-INVALID-METHOD)
        (asserts! (is-valid-currency currency) ERR-CURRENCY-NOT-SUPPORTED)
        (asserts! (< fraud-score (var-get fraud-threshold)) ERR-FRAUD-DETECTED)
        
        (map-set payments
            { payment-id: payment-id }
            {
                customer: customer,
                amount: amount,
                currency: currency,
                method: method,
                status: STATUS-PENDING,
                reference: reference,
                timestamp: block-height,
                retry-count: u0,
                fraud-score: fraud-score,
                processor-fee: processing-fee,
                gateway-response: "payment-initiated"
            }
        )
        
        (var-set payment-counter payment-id)
        (var-set total-processed (+ (var-get total-processed) amount))
        (var-set total-fees (+ (var-get total-fees) processing-fee))
        (ok payment-id)
    )
)

(define-public (complete-payment (payment-id uint) (gateway-response (string-ascii 100)))
    (let (
        (payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status payment) STATUS-PENDING) ERR-PAYMENT-FAILED)
        
        (map-set payments
            { payment-id: payment-id }
            (merge payment {
                status: STATUS-COMPLETED,
                gateway-response: gateway-response
            })
        )
        
        ;; Update success rate
        (let (
            (total-payments (var-get payment-counter))
            (successful-payments (+ total-payments u1))
        )
            (var-set success-rate (/ (* successful-payments u100) total-payments))
        )
        
        (ok payment-id)
    )
)

(define-public (fail-payment (payment-id uint) (failure-reason (string-ascii 100)))
    (let (
        (payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
        (retry-count (get retry-count payment))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status payment) STATUS-PENDING) ERR-PAYMENT-FAILED)
        
        (if (should-retry-payment retry-count failure-reason)
            ;; Schedule retry
            (map-set payments
                { payment-id: payment-id }
                (merge payment {
                    retry-count: (+ retry-count u1),
                    gateway-response: failure-reason
                })
            )
            ;; Mark as failed
            (map-set payments
                { payment-id: payment-id }
                (merge payment {
                    status: STATUS-FAILED,
                    gateway-response: failure-reason
                })
            )
        )
        
        (ok payment-id)
    )
)

(define-public (add-payment-method (customer principal) (method-id uint) (method-type (string-ascii 20)) (is-primary bool))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (is-valid-payment-method method-type) ERR-INVALID-METHOD)
        
        (map-set payment-methods
            { customer: customer, method-id: method-id }
            {
                method-type: method-type,
                is-primary: is-primary,
                is-active: true,
                last-used: block-height,
                failure-count: u0,
                success-rate: u100,
                currency-support: "USD,EUR"
            }
        )
        
        (ok method-id)
    )
)

(define-public (process-refund (payment-id uint) (refund-amount uint) (reason (string-ascii 100)))
    (let (
        (payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
        (refund-id (+ (var-get refund-counter) u1))
        (processing-fee (/ (* refund-amount u50) u10000)) ;; 0.5% refund processing fee
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status payment) STATUS-COMPLETED) ERR-PAYMENT-FAILED)
        (asserts! (> refund-amount u0) ERR-INVALID-AMOUNT)
        (asserts! (<= refund-amount (get amount payment)) ERR-INVALID-AMOUNT)
        (asserts! (< (- block-height (get timestamp payment)) u518400) ERR-REFUND-EXPIRED) ;; 360 days
        
        (map-set refunds
            { refund-id: refund-id }
            {
                original-payment: payment-id,
                customer: (get customer payment),
                amount: refund-amount,
                reason: reason,
                status: STATUS-PENDING,
                processed-at: block-height,
                processor-fee: processing-fee
            }
        )
        
        (var-set refund-counter refund-id)
        (ok refund-id)
    )
)

(define-public (update-billing-schedule (customer principal) (next-billing uint) (billing-cycle uint) (preferred-method uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (> billing-cycle u0) ERR-INVALID-AMOUNT)
        
        (map-set billing-schedules
            { customer: customer }
            {
                next-billing: next-billing,
                billing-cycle: billing-cycle,
                retry-schedule: u0,
                preferred-method: preferred-method,
                grace-period: u10080, ;; 7 days in minutes
                dunning-level: u0
            }
        )
        
        (ok customer)
    )
)

(define-public (update-fraud-indicators (customer principal) (risk-score uint) (device-fingerprint (string-ascii 100)))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        
        (map-set fraud-indicators
            { customer: customer }
            {
                risk-score: risk-score,
                velocity-score: (if (> risk-score u50) u20 u0),
                device-fingerprint: device-fingerprint,
                geo-risk: u0,
                blacklist-matches: u0,
                verification-level: (if (< risk-score u25) u3 (if (< risk-score u50) u2 u1))
            }
        )
        
        (ok customer)
    )
)

;; Read-only functions
(define-read-only (get-payment (payment-id uint))
    (map-get? payments { payment-id: payment-id })
)

(define-read-only (get-payment-method (customer principal) (method-id uint))
    (map-get? payment-methods { customer: customer, method-id: method-id })
)

(define-read-only (get-billing-schedule (customer principal))
    (map-get? billing-schedules { customer: customer })
)

(define-read-only (get-refund (refund-id uint))
    (map-get? refunds { refund-id: refund-id })
)

(define-read-only (get-fraud-indicators (customer principal))
    (map-get? fraud-indicators { customer: customer })
)

(define-read-only (get-processor-config (processor (string-ascii 20)))
    (map-get? processor-config { processor: processor })
)

(define-read-only (get-processing-metrics)
    {
        total-payments: (var-get payment-counter),
        total-processed: (var-get total-processed),
        total-fees: (var-get total-fees),
        success-rate: (var-get success-rate),
        total-refunds: (var-get refund-counter)
    }
)

(define-read-only (calculate-payment-fee (amount uint) (method (string-ascii 20)) (currency (string-ascii 10)))
    (calculate-processing-fee amount method currency)
)

(define-read-only (is-payment-method-valid (method (string-ascii 20)))
    (is-valid-payment-method method)
)

(define-read-only (get-contract-owner)
    (var-get contract-owner)
)

(define-read-only (get-next-retry-time (payment-id uint))
    (match (map-get? payments { payment-id: payment-id })
        payment (let (
            (retry-delay (get-retry-delay (get retry-count payment)))
        )
            (ok (+ (get timestamp payment) retry-delay))
        )
        ERR-PAYMENT-NOT-FOUND
    )
)
