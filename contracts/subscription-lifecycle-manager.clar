;; Subscription Lifecycle Manager
;; Manages subscription lifecycles, tracks usage patterns, predicts churn, and optimizes pricing

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-SUBSCRIPTION-NOT-FOUND (err u101))
(define-constant ERR-INVALID-TIER (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-SUBSCRIPTION-EXPIRED (err u104))
(define-constant ERR-ALREADY-EXISTS (err u105))
(define-constant ERR-INVALID-CYCLE (err u106))

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Subscription tiers
(define-constant TIER-BASIC "basic")
(define-constant TIER-PREMIUM "premium")
(define-constant TIER-ENTERPRISE "enterprise")

;; Churn risk levels
(define-constant RISK-LOW u1)
(define-constant RISK-MEDIUM u2)
(define-constant RISK-HIGH u3)
(define-constant RISK-CRITICAL u4)

;; Data structures
(define-map subscriptions
    { customer: principal }
    {
        tier: (string-ascii 20),
        price: uint,
        billing-cycle: uint,
        start-date: uint,
        end-date: uint,
        status: (string-ascii 10),
        usage-count: uint,
        last-activity: uint,
        churn-score: uint,
        lifetime-value: uint,
        payment-failures: uint
    }
)

(define-map subscription-usage
    { customer: principal, period: uint }
    {
        usage-amount: uint,
        feature-usage: uint,
        login-count: uint,
        support-tickets: uint
    }
)

(define-map tier-pricing
    { tier: (string-ascii 20) }
    {
        base-price: uint,
        usage-price: uint,
        max-usage: uint,
        features: uint
    }
)

(define-map customer-segments
    { segment: (string-ascii 20) }
    {
        churn-threshold: uint,
        retention-offer: uint,
        price-elasticity: uint
    }
)

;; Data variables
(define-data-var total-subscriptions uint u0)
(define-data-var total-revenue uint u0)
(define-data-var churn-rate uint u0)

;; Initialize tier pricing
(map-set tier-pricing
    { tier: TIER-BASIC }
    {
        base-price: u999,
        usage-price: u10,
        max-usage: u1000,
        features: u5
    }
)

(map-set tier-pricing
    { tier: TIER-PREMIUM }
    {
        base-price: u2999,
        usage-price: u15,
        max-usage: u5000,
        features: u15
    }
)

(map-set tier-pricing
    { tier: TIER-ENTERPRISE }
    {
        base-price: u9999,
        usage-price: u25,
        max-usage: u50000,
        features: u50
    }
)

;; Initialize customer segments
(map-set customer-segments
    { segment: "high-value" }
    {
        churn-threshold: u30,
        retention-offer: u20,
        price-elasticity: u15
    }
)

(map-set customer-segments
    { segment: "standard" }
    {
        churn-threshold: u50,
        retention-offer: u15,
        price-elasticity: u25
    }
)

(map-set customer-segments
    { segment: "price-sensitive" }
    {
        churn-threshold: u70,
        retention-offer: u30,
        price-elasticity: u40
    }
)

;; Private functions
(define-private (is-valid-tier (tier (string-ascii 20)))
    (or (is-eq tier TIER-BASIC)
        (or (is-eq tier TIER-PREMIUM)
            (is-eq tier TIER-ENTERPRISE)))
)

(define-private (calculate-churn-score (customer principal))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) u0))
        (days-inactive (- block-height (get last-activity subscription)))
        (payment-failures (get payment-failures subscription))
        (usage-trend (get-usage-trend customer))
    )
        (+ 
            (if (> days-inactive u30) u25 u0)
            (* payment-failures u15)
            (if (< usage-trend u50) u20 u0)
            (if (< (get usage-count subscription) u10) u15 u0)
        )
    )
)

(define-private (get-usage-trend (customer principal))
    (let (
        (current-period (/ block-height u1000))
        (current-usage (default-to u0 
            (get usage-amount (map-get? subscription-usage { customer: customer, period: current-period }))))
        (previous-usage (default-to u0 
            (get usage-amount (map-get? subscription-usage { customer: customer, period: (- current-period u1) }))))
    )
        (if (> previous-usage u0)
            (/ (* current-usage u100) previous-usage)
            u100
        )
    )
)

(define-private (calculate-lifetime-value (customer principal))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) u0))
        (months-active (/ (- block-height (get start-date subscription)) u4320)) ;; Approximate blocks per month
        (monthly-revenue (get price subscription))
        (churn-probability (/ (get churn-score subscription) u100))
        (predicted-lifetime (if (> churn-probability u0) (/ u100 churn-probability) u24))
    )
        (* monthly-revenue predicted-lifetime)
    )
)

(define-private (update-subscription-metrics (customer principal))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) false))
        (new-churn-score (calculate-churn-score customer))
        (new-lifetime-value (calculate-lifetime-value customer))
    )
        (map-set subscriptions
            { customer: customer }
            (merge subscription {
                churn-score: new-churn-score,
                lifetime-value: new-lifetime-value,
                last-activity: block-height
            })
        )
        true
    )
)

;; Public functions
(define-public (create-subscription (customer principal) (price uint) (billing-cycle uint) (tier (string-ascii 20)))
    (let (
        (existing-subscription (map-get? subscriptions { customer: customer }))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (is-none existing-subscription) ERR-ALREADY-EXISTS)
        (asserts! (is-valid-tier tier) ERR-INVALID-TIER)
        (asserts! (> price u0) ERR-INVALID-AMOUNT)
        (asserts! (and (>= billing-cycle u7) (<= billing-cycle u365)) ERR-INVALID-CYCLE)
        
        (map-set subscriptions
            { customer: customer }
            {
                tier: tier,
                price: price,
                billing-cycle: billing-cycle,
                start-date: block-height,
                end-date: (+ block-height (* billing-cycle u144)), ;; Approximate blocks per day
                status: "active",
                usage-count: u0,
                last-activity: block-height,
                churn-score: u0,
                lifetime-value: price,
                payment-failures: u0
            }
        )
        
        (var-set total-subscriptions (+ (var-get total-subscriptions) u1))
        (ok customer)
    )
)

(define-public (update-subscription (customer principal) (new-tier (string-ascii 20)) (new-price uint))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) ERR-SUBSCRIPTION-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (is-valid-tier new-tier) ERR-INVALID-TIER)
        (asserts! (> new-price u0) ERR-INVALID-AMOUNT)
        
        (map-set subscriptions
            { customer: customer }
            (merge subscription {
                tier: new-tier,
                price: new-price,
                last-activity: block-height
            })
        )
        
        (update-subscription-metrics customer)
        (ok customer)
    )
)

(define-public (cancel-subscription (customer principal))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) ERR-SUBSCRIPTION-NOT-FOUND))
    )
        (asserts! (or (is-eq tx-sender customer) (is-eq tx-sender (var-get contract-owner))) ERR-NOT-AUTHORIZED)
        
        (map-set subscriptions
            { customer: customer }
            (merge subscription {
                status: "cancelled",
                end-date: block-height
            })
        )
        
        (var-set total-subscriptions (- (var-get total-subscriptions) u1))
        (ok customer)
    )
)

(define-public (renew-subscription (customer principal))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) ERR-SUBSCRIPTION-NOT-FOUND))
        (billing-cycle (get billing-cycle subscription))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status subscription) "active") ERR-SUBSCRIPTION-EXPIRED)
        
        (map-set subscriptions
            { customer: customer }
            (merge subscription {
                end-date: (+ block-height (* billing-cycle u144)),
                payment-failures: u0,
                last-activity: block-height
            })
        )
        
        (var-set total-revenue (+ (var-get total-revenue) (get price subscription)))
        (update-subscription-metrics customer)
        (ok customer)
    )
)

(define-public (record-usage (customer principal) (usage-amount uint) (feature-count uint))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) ERR-SUBSCRIPTION-NOT-FOUND))
        (current-period (/ block-height u1000))
        (existing-usage (map-get? subscription-usage { customer: customer, period: current-period }))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        
        (map-set subscription-usage
            { customer: customer, period: current-period }
            {
                usage-amount: usage-amount,
                feature-usage: feature-count,
                login-count: (if (is-some existing-usage) 
                    (+ (get login-count (unwrap-panic existing-usage)) u1) u1),
                support-tickets: (if (is-some existing-usage) 
                    (get support-tickets (unwrap-panic existing-usage)) u0)
            }
        )
        
        (map-set subscriptions
            { customer: customer }
            (merge subscription {
                usage-count: (+ (get usage-count subscription) usage-amount),
                last-activity: block-height
            })
        )
        
        (update-subscription-metrics customer)
        (ok usage-amount)
    )
)

(define-public (record-payment-failure (customer principal))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) ERR-SUBSCRIPTION-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        
        (map-set subscriptions
            { customer: customer }
            (merge subscription {
                payment-failures: (+ (get payment-failures subscription) u1)
            })
        )
        
        (update-subscription-metrics customer)
        (ok (get payment-failures subscription))
    )
)

;; Read-only functions
(define-read-only (get-subscription (customer principal))
    (map-get? subscriptions { customer: customer })
)

(define-read-only (get-churn-risk (customer principal))
    (match (map-get? subscriptions { customer: customer })
        subscription (let (
            (churn-score (get churn-score subscription))
        )
            (ok (if (<= churn-score u25) RISK-LOW
                (if (<= churn-score u50) RISK-MEDIUM
                    (if (<= churn-score u75) RISK-HIGH RISK-CRITICAL))))
        )
        ERR-SUBSCRIPTION-NOT-FOUND
    )
)

(define-read-only (get-customer-lifetime-value (customer principal))
    (let (
        (subscription (unwrap! (map-get? subscriptions { customer: customer }) ERR-SUBSCRIPTION-NOT-FOUND))
    )
        (ok (get lifetime-value subscription))
    )
)

(define-read-only (get-usage-data (customer principal) (period uint))
    (map-get? subscription-usage { customer: customer, period: period })
)

(define-read-only (get-tier-pricing (tier (string-ascii 20)))
    (map-get? tier-pricing { tier: tier })
)

(define-read-only (get-subscription-metrics)
    {
        total-subscriptions: (var-get total-subscriptions),
        total-revenue: (var-get total-revenue),
        churn-rate: (var-get churn-rate)
    }
)

(define-read-only (is-subscription-active (customer principal))
    (match (map-get? subscriptions { customer: customer })
        subscription (ok (and 
            (is-eq (get status subscription) "active")
            (> (get end-date subscription) block-height)
        ))
        ERR-SUBSCRIPTION-NOT-FOUND
    )
)

(define-read-only (get-contract-owner)
    (var-get contract-owner)
)
