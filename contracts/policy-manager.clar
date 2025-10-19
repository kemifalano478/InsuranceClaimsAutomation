;; title: policy-manager
;; version: 1.0.0
;; summary: Insurance Policy Management Smart Contract
;; description: Manages insurance policy creation, updates, validation, and lifecycle

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u1000))
(define-constant ERR-POLICY-NOT-FOUND (err u1001))
(define-constant ERR-POLICY-EXPIRED (err u1002))
(define-constant ERR-POLICY-ALREADY-EXISTS (err u1003))
(define-constant ERR-INVALID-PREMIUM (err u1004))
(define-constant ERR-INVALID-COVERAGE (err u1005))
(define-constant ERR-INVALID-DATES (err u1006))
(define-constant ERR-INSUFFICIENT-PREMIUM (err u1007))
(define-constant ERR-POLICY-SUSPENDED (err u1008))
(define-constant ERR-INVALID-BENEFICIARY (err u1009))
(define-constant ERR-POLICY-CANCELLED (err u1010))

;; Policy status constants
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-EXPIRED u2)
(define-constant STATUS-SUSPENDED u3)
(define-constant STATUS-CANCELLED u4)
(define-constant STATUS-PENDING u5)

;; Coverage type constants
(define-constant COVERAGE-AUTO u100)
(define-constant COVERAGE-HEALTH u200)
(define-constant COVERAGE-PROPERTY u300)
(define-constant COVERAGE-TRAVEL u400)
(define-constant COVERAGE-LIFE u500)

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Policy counter for unique IDs
(define-data-var policy-counter uint u0)

;; Total policies created
(define-data-var total-policies uint u0)

;; Total premium collected
(define-data-var total-premium-collected uint u0)

;; Contract paused state
(define-data-var contract-paused bool false)

;; Policy data structure
(define-map policies uint {
    policy-holder: principal,
    beneficiary: principal,
    coverage-type: uint,
    coverage-amount: uint,
    premium-amount: uint,
    start-date: uint,
    end-date: uint,
    status: uint,
    created-at: uint,
    last-updated: uint,
    premium-paid: uint,
    total-claims: uint,
    policy-terms: (string-ascii 500)
})

;; Policy holder mapping for quick lookup
(define-map policy-holders principal (list 20 uint))

;; Premium payment tracking
(define-map premium-payments {
    policy-id: uint,
    payment-id: uint
} {
    amount: uint,
    payment-date: uint,
    payment-method: (string-ascii 50),
    transaction-id: (string-ascii 100)
})

;; Payment counter for unique payment IDs
(define-data-var payment-counter uint u0)

;; Authorized agents for policy management
(define-map authorized-agents principal bool)

;; Policy templates for standardization
(define-map policy-templates uint {
    template-name: (string-ascii 100),
    coverage-type: uint,
    base-premium: uint,
    coverage-limits: uint,
    terms-template: (string-ascii 500),
    active: bool
})

;; Template counter
(define-data-var template-counter uint u0)

;; Create new insurance policy
(define-public (create-policy
    (beneficiary principal)
    (coverage-type uint)
    (coverage-amount uint)
    (premium-amount uint)
    (policy-duration uint)
    (policy-terms (string-ascii 500))
)
    (let (
        (policy-id (+ (var-get policy-counter) u1))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        (end-date (+ current-time (* policy-duration u86400)))
        (caller tx-sender)
    )
        (asserts! (not (var-get contract-paused)) (err u9999))
        (asserts! (> premium-amount u0) ERR-INVALID-PREMIUM)
        (asserts! (> coverage-amount u0) ERR-INVALID-COVERAGE)
        (asserts! (> policy-duration u0) ERR-INVALID-DATES)
        (asserts! (is-valid-coverage-type coverage-type) ERR-INVALID-COVERAGE)
        
        ;; Create the policy
        (map-set policies policy-id {
            policy-holder: caller,
            beneficiary: beneficiary,
            coverage-type: coverage-type,
            coverage-amount: coverage-amount,
            premium-amount: premium-amount,
            start-date: current-time,
            end-date: end-date,
            status: STATUS-PENDING,
            created-at: current-time,
            last-updated: current-time,
            premium-paid: u0,
            total-claims: u0,
            policy-terms: policy-terms
        })
        
        ;; Update policy holder mapping
        (update-policy-holder-list caller policy-id)
        
        ;; Update counters
        (var-set policy-counter policy-id)
        (var-set total-policies (+ (var-get total-policies) u1))
        
        (ok policy-id)
    )
)

;; Activate policy after premium payment
(define-public (activate-policy (policy-id uint) (payment-amount uint))
    (let (
        (policy (unwrap! (map-get? policies policy-id) ERR-POLICY-NOT-FOUND))
        (caller tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (not (var-get contract-paused)) (err u9999))
        (asserts! (is-eq (get policy-holder policy) caller) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status policy) STATUS-PENDING) ERR-POLICY-ALREADY-EXISTS)
        (asserts! (>= payment-amount (get premium-amount policy)) ERR-INSUFFICIENT-PREMIUM)
        
        ;; Update policy status and payment info
        (map-set policies policy-id (merge policy {
            status: STATUS-ACTIVE,
            premium-paid: (+ (get premium-paid policy) payment-amount),
            last-updated: current-time
        }))
        
        ;; Record premium payment
        (record-premium-payment policy-id payment-amount "stx-transfer" "blockchain-tx")
        
        ;; Update total premium collected
        (var-set total-premium-collected (+ (var-get total-premium-collected) payment-amount))
        
        (ok true)
    )
)

;; Update policy details (only by authorized agents or policy holder)
(define-public (update-policy
    (policy-id uint)
    (new-beneficiary (optional principal))
    (new-coverage-amount (optional uint))
    (new-terms (optional (string-ascii 500)))
)
    (let (
        (policy (unwrap! (map-get? policies policy-id) ERR-POLICY-NOT-FOUND))
        (caller tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        (is-authorized (or (is-eq caller (get policy-holder policy)) (is-authorized-agent caller)))
    )
        (asserts! (not (var-get contract-paused)) (err u9999))
        (asserts! is-authorized ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-SUSPENDED)
        (asserts! (< current-time (get end-date policy)) ERR-POLICY-EXPIRED)
        
        ;; Update policy with new values if provided
        (map-set policies policy-id (merge policy {
            beneficiary: (default-to (get beneficiary policy) new-beneficiary),
            coverage-amount: (default-to (get coverage-amount policy) new-coverage-amount),
            policy-terms: (default-to (get policy-terms policy) new-terms),
            last-updated: current-time
        }))
        
        (ok true)
    )
)

;; Suspend policy (only by authorized agents)
(define-public (suspend-policy (policy-id uint) (reason (string-ascii 200)))
    (let (
        (policy (unwrap! (map-get? policies policy-id) ERR-POLICY-NOT-FOUND))
        (caller tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (not (var-get contract-paused)) (err u9999))
        (asserts! (or (is-eq caller (var-get contract-owner)) (is-authorized-agent caller)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-ALREADY-EXISTS)
        
        ;; Update policy status to suspended
        (map-set policies policy-id (merge policy {
            status: STATUS-SUSPENDED,
            last-updated: current-time
        }))
        
        (ok true)
    )
)

;; Cancel policy
(define-public (cancel-policy (policy-id uint))
    (let (
        (policy (unwrap! (map-get? policies policy-id) ERR-POLICY-NOT-FOUND))
        (caller tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        (is-authorized (or (is-eq caller (get policy-holder policy)) (is-authorized-agent caller)))
    )
        (asserts! (not (var-get contract-paused)) (err u9999))
        (asserts! is-authorized ERR-NOT-AUTHORIZED)
        (asserts! (not (is-eq (get status policy) STATUS-CANCELLED)) ERR-POLICY-CANCELLED)
        
        ;; Update policy status to cancelled
        (map-set policies policy-id (merge policy {
            status: STATUS-CANCELLED,
            last-updated: current-time
        }))
        
        (ok true)
    )
)

;; Add authorized agent (only contract owner)
(define-public (add-authorized-agent (agent principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (map-set authorized-agents agent true)
        (ok true)
    )
)

;; Remove authorized agent (only contract owner)
(define-public (remove-authorized-agent (agent principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (map-delete authorized-agents agent)
        (ok true)
    )
)

;; Get policy details
(define-read-only (get-policy (policy-id uint))
    (map-get? policies policy-id)
)

;; Get policies for a specific holder
(define-read-only (get-policy-holder-policies (holder principal))
    (default-to (list) (map-get? policy-holders holder))
)

;; Check if policy is active and valid
(define-read-only (is-policy-active (policy-id uint))
    (match (map-get? policies policy-id)
        policy (let ((current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1)))))
                (and 
                    (is-eq (get status policy) STATUS-ACTIVE)
                    (< current-time (get end-date policy))
                )
        )
        false
    )
)

;; Get total policies count
(define-read-only (get-total-policies)
    (var-get total-policies)
)

;; Get total premium collected
(define-read-only (get-total-premium-collected)
    (var-get total-premium-collected)
)

;; Check if user is authorized agent
(define-read-only (is-authorized-agent (agent principal))
    (default-to false (map-get? authorized-agents agent))
)

;; Get contract owner
(define-read-only (get-contract-owner)
    (var-get contract-owner)
)

;; Get contract status
(define-read-only (is-contract-paused)
    (var-get contract-paused)
)

;; Validate coverage type
(define-read-only (is-valid-coverage-type (coverage-type uint))
    (or
        (is-eq coverage-type COVERAGE-AUTO)
        (is-eq coverage-type COVERAGE-HEALTH)
        (is-eq coverage-type COVERAGE-PROPERTY)
        (is-eq coverage-type COVERAGE-TRAVEL)
        (is-eq coverage-type COVERAGE-LIFE)
    )
)

;; Update policy holder list (private function)
(define-private (update-policy-holder-list (holder principal) (policy-id uint))
    (let (
        (current-list (default-to (list) (map-get? policy-holders holder)))
        (updated-list (unwrap-panic (as-max-len? (append current-list policy-id) u20)))
    )
        (map-set policy-holders holder updated-list)
    )
)

;; Record premium payment (private function)
(define-private (record-premium-payment
    (policy-id uint)
    (amount uint)
    (method (string-ascii 50))
    (tx-id (string-ascii 100))
)
    (let (
        (payment-id (+ (var-get payment-counter) u1))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (map-set premium-payments 
            {policy-id: policy-id, payment-id: payment-id}
            {
                amount: amount,
                payment-date: current-time,
                payment-method: method,
                transaction-id: tx-id
            }
        )
        (var-set payment-counter payment-id)
    )
)

;; Emergency pause contract (only owner)
(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (var-set contract-paused true)
        (ok true)
    )
)

;; Unpause contract (only owner)
(define-public (unpause-contract)
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (var-set contract-paused false)
        (ok true)
    )
)

