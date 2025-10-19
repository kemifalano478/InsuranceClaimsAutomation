;; title: claims-processor
;; version: 1.0.0
;; summary: Automated Insurance Claims Processing Smart Contract
;; description: Evaluates claims against policy criteria and automates approval/rejection decisions

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u2000))
(define-constant ERR-CLAIM-NOT-FOUND (err u2001))
(define-constant ERR-POLICY-NOT-FOUND (err u2002))
(define-constant ERR-POLICY-INACTIVE (err u2003))
(define-constant ERR-CLAIM-ALREADY-EXISTS (err u2004))
(define-constant ERR-INVALID-CLAIM-AMOUNT (err u2005))
(define-constant ERR-CLAIM-ALREADY-PROCESSED (err u2006))
(define-constant ERR-INSUFFICIENT-COVERAGE (err u2007))
(define-constant ERR-CLAIM-EXPIRED (err u2008))
(define-constant ERR-INVALID-EVIDENCE (err u2009))
(define-constant ERR-DUPLICATE-CLAIM (err u2010))
(define-constant ERR-FRAUDULENT-CLAIM (err u2011))
(define-constant ERR-CONTRACT-PAUSED (err u2012))

;; Claim status constants
(define-constant STATUS-PENDING u1)
(define-constant STATUS-APPROVED u2)
(define-constant STATUS-REJECTED u3)
(define-constant STATUS-INVESTIGATING u4)
(define-constant STATUS-PAID u5)
(define-constant STATUS-CANCELLED u6)

;; Claim type constants
(define-constant CLAIM-AUTO-ACCIDENT u101)
(define-constant CLAIM-AUTO-THEFT u102)
(define-constant CLAIM-HEALTH-MEDICAL u201)
(define-constant CLAIM-HEALTH-EMERGENCY u202)
(define-constant CLAIM-PROPERTY-FIRE u301)
(define-constant CLAIM-PROPERTY-THEFT u302)
(define-constant CLAIM-TRAVEL-DELAY u401)
(define-constant CLAIM-TRAVEL-CANCELLATION u402)
(define-constant CLAIM-LIFE-DEATH u501)

;; Priority levels
(define-constant PRIORITY-LOW u1)
(define-constant PRIORITY-MEDIUM u2)
(define-constant PRIORITY-HIGH u3)
(define-constant PRIORITY-CRITICAL u4)

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Claim counter for unique IDs
(define-data-var claim-counter uint u0)

;; Total claims processed
(define-data-var total-claims uint u0)

;; Total approved claims
(define-data-var total-approved-claims uint u0)

;; Total claim amount processed
(define-data-var total-claim-amount uint u0)

;; Contract paused state
(define-data-var contract-paused bool false)

;; Maximum auto-approval amount
(define-data-var max-auto-approval-amount uint u50000)

;; Claim processing timeout (in seconds)
(define-data-var claim-timeout uint u259200) ;; 3 days

;; Claims data structure
(define-map claims uint {
    claimant: principal,
    policy-id: uint,
    claim-type: uint,
    claim-amount: uint,
    incident-date: uint,
    claim-date: uint,
    status: uint,
    priority: uint,
    evidence-hash: (string-ascii 100),
    description: (string-ascii 500),
    decision-reason: (string-ascii 300),
    processed-by: (optional principal),
    processed-at: (optional uint),
    payout-amount: uint,
    investigation-notes: (string-ascii 1000)
})

;; Policy validation cache for quick lookups
(define-map policy-cache uint {
    policy-holder: principal,
    coverage-type: uint,
    coverage-amount: uint,
    status: uint,
    end-date: uint,
    total-claims: uint
})

;; Claim evidence tracking
(define-map claim-evidence {
    claim-id: uint,
    evidence-id: uint
} {
    evidence-type: (string-ascii 50),
    evidence-hash: (string-ascii 100),
    submitted-at: uint,
    verified: bool
})

;; Evidence counter
(define-data-var evidence-counter uint u0)

;; Authorized adjusters for manual claim processing
(define-map authorized-adjusters principal bool)

;; Fraud detection patterns
(define-map fraud-patterns (string-ascii 100) {
    pattern-description: (string-ascii 200),
    risk-score: uint,
    auto-flag: bool
})

;; Claims history for fraud detection
(define-map claimant-history principal {
    total-claims: uint,
    total-amount: uint,
    last-claim-date: uint,
    suspicious-activity: bool
})

;; Submit new insurance claim
(define-public (submit-claim
    (policy-id uint)
    (claim-type uint)
    (claim-amount uint)
    (incident-date uint)
    (evidence-hash (string-ascii 100))
    (description (string-ascii 500))
)
    (let (
        (claim-id (+ (var-get claim-counter) u1))
        (claimant tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
        (asserts! (> claim-amount u0) ERR-INVALID-CLAIM-AMOUNT)
        (asserts! (<= incident-date current-time) ERR-INVALID-EVIDENCE)
        (asserts! (is-valid-claim-type claim-type) ERR-INVALID-CLAIM-AMOUNT)
        
        ;; Validate policy exists and is active
        (let ((policy-valid (validate-policy policy-id claimant)))
            (asserts! policy-valid ERR-POLICY-INACTIVE)
            
            ;; Check for duplicate claims
            (asserts! (not (has-duplicate-claim claimant policy-id incident-date)) ERR-DUPLICATE-CLAIM)
            
            ;; Create the claim
            (map-set claims claim-id {
                claimant: claimant,
                policy-id: policy-id,
                claim-type: claim-type,
                claim-amount: claim-amount,
                incident-date: incident-date,
                claim-date: current-time,
                status: STATUS-PENDING,
                priority: (calculate-claim-priority claim-type claim-amount),
                evidence-hash: evidence-hash,
                description: description,
                decision-reason: "",
                processed-by: none,
                processed-at: none,
                payout-amount: u0,
                investigation-notes: ""
            })
            
            ;; Update claim counter and totals
            (var-set claim-counter claim-id)
            (var-set total-claims (+ (var-get total-claims) u1))
            
            ;; Update claimant history
            (update-claimant-history claimant claim-amount current-time)
            
            ;; Attempt automatic processing
            (try! (auto-process-claim claim-id))
            
            (ok claim-id)
        )
    )
)

;; Process claim automatically based on predefined rules
(define-public (auto-process-claim (claim-id uint))
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (is-eq (get status claim) STATUS-PENDING) ERR-CLAIM-ALREADY-PROCESSED)
        
        ;; Check if claim is eligible for auto-processing
        (if (is-eligible-for-auto-approval claim)
            ;; Auto-approve
            (begin
                (try! (approve-claim claim-id (get claim-amount claim) "Automatic approval - meets criteria"))
                (ok true)
            )
            ;; Check for fraud indicators
            (if (detect-potential-fraud claim)
                ;; Flag for investigation
                (begin
                    (map-set claims claim-id (merge claim {
                        status: STATUS-INVESTIGATING,
                        decision-reason: "Flagged for potential fraud - manual review required",
                        processed-at: (some current-time)
                    }))
                    (ok true)
                )
                ;; Require manual review
                (begin
                    (map-set claims claim-id (merge claim {
                        priority: PRIORITY-MEDIUM,
                        decision-reason: "Requires manual review"
                    }))
                    (ok true)
                )
            )
        )
    )
)

;; Manually approve claim (authorized adjusters only)
(define-public (approve-claim 
    (claim-id uint) 
    (payout-amount uint) 
    (reason (string-ascii 300))
)
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
        (adjuster tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (or (is-authorized-adjuster adjuster) (auto-approval-eligible? claim-id)) ERR-NOT-AUTHORIZED)
        (asserts! (or (is-eq (get status claim) STATUS-PENDING) (is-eq (get status claim) STATUS-INVESTIGATING)) ERR-CLAIM-ALREADY-PROCESSED)
        (asserts! (<= payout-amount (get claim-amount claim)) ERR-INVALID-CLAIM-AMOUNT)
        
        ;; Validate payout doesn't exceed coverage
        (let ((coverage-valid (validate-coverage-limit (get policy-id claim) payout-amount)))
            (asserts! coverage-valid ERR-INSUFFICIENT-COVERAGE)
            
            ;; Approve the claim
            (map-set claims claim-id (merge claim {
                status: STATUS-APPROVED,
                payout-amount: payout-amount,
                decision-reason: reason,
                processed-by: (some adjuster),
                processed-at: (some current-time)
            }))
            
            ;; Update totals
            (var-set total-approved-claims (+ (var-get total-approved-claims) u1))
            (var-set total-claim-amount (+ (var-get total-claim-amount) payout-amount))
            
            (ok true)
        )
    )
)

;; Reject claim
(define-public (reject-claim 
    (claim-id uint) 
    (reason (string-ascii 300))
)
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
        (adjuster tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (is-authorized-adjuster adjuster) ERR-NOT-AUTHORIZED)
        (asserts! (or (is-eq (get status claim) STATUS-PENDING) (is-eq (get status claim) STATUS-INVESTIGATING)) ERR-CLAIM-ALREADY-PROCESSED)
        
        ;; Reject the claim
        (map-set claims claim-id (merge claim {
            status: STATUS-REJECTED,
            decision-reason: reason,
            processed-by: (some adjuster),
            processed-at: (some current-time)
        }))
        
        (ok true)
    )
)

;; Add evidence to existing claim
(define-public (add-claim-evidence
    (claim-id uint)
    (evidence-type (string-ascii 50))
    (evidence-hash (string-ascii 100))
)
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
        (evidence-id (+ (var-get evidence-counter) u1))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        (caller tx-sender)
    )
        (asserts! (or (is-eq caller (get claimant claim)) (is-authorized-adjuster caller)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-PENDING) ERR-CLAIM-ALREADY-PROCESSED)
        
        ;; Add evidence
        (map-set claim-evidence 
            {claim-id: claim-id, evidence-id: evidence-id}
            {
                evidence-type: evidence-type,
                evidence-hash: evidence-hash,
                submitted-at: current-time,
                verified: false
            }
        )
        
        (var-set evidence-counter evidence-id)
        (ok evidence-id)
    )
)

;; Update claim status to paid (after payout)
(define-public (mark-claim-paid (claim-id uint))
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
        (caller tx-sender)
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (is-authorized-adjuster caller) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-APPROVED) ERR-CLAIM-ALREADY-PROCESSED)
        
        ;; Mark as paid
        (map-set claims claim-id (merge claim {
            status: STATUS-PAID,
            processed-at: (some current-time)
        }))
        
        (ok true)
    )
)

;; Add authorized adjuster (only contract owner)
(define-public (add-authorized-adjuster (adjuster principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (map-set authorized-adjusters adjuster true)
        (ok true)
    )
)

;; Remove authorized adjuster (only contract owner)
(define-public (remove-authorized-adjuster (adjuster principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (map-delete authorized-adjusters adjuster)
        (ok true)
    )
)

;; Get claim details
(define-read-only (get-claim (claim-id uint))
    (map-get? claims claim-id)
)

;; Get claims by claimant
(define-read-only (get-claimant-history-info (claimant principal))
    (map-get? claimant-history claimant)
)

;; Check if adjuster is authorized
(define-read-only (is-authorized-adjuster (adjuster principal))
    (or 
        (is-eq adjuster (var-get contract-owner))
        (default-to false (map-get? authorized-adjusters adjuster))
    )
)

;; Get total claims statistics
(define-read-only (get-claims-statistics)
    {
        total-claims: (var-get total-claims),
        total-approved: (var-get total-approved-claims),
        total-amount: (var-get total-claim-amount),
        approval-rate: (if (> (var-get total-claims) u0)
                         (/ (* (var-get total-approved-claims) u100) (var-get total-claims))
                         u0)
    }
)

;; Get contract settings
(define-read-only (get-contract-settings)
    {
        max-auto-approval: (var-get max-auto-approval-amount),
        claim-timeout: (var-get claim-timeout),
        contract-paused: (var-get contract-paused),
        contract-owner: (var-get contract-owner)
    }
)

;; Validate if policy is active and belongs to claimant
(define-private (validate-policy (policy-id uint) (claimant principal))
    ;; This would integrate with policy-manager contract
    ;; For now, return true as placeholder
    true
)

;; Check if claim type is valid
(define-private (is-valid-claim-type (claim-type uint))
    (or
        (is-eq claim-type CLAIM-AUTO-ACCIDENT)
        (is-eq claim-type CLAIM-AUTO-THEFT)
        (is-eq claim-type CLAIM-HEALTH-MEDICAL)
        (is-eq claim-type CLAIM-HEALTH-EMERGENCY)
        (is-eq claim-type CLAIM-PROPERTY-FIRE)
        (is-eq claim-type CLAIM-PROPERTY-THEFT)
        (is-eq claim-type CLAIM-TRAVEL-DELAY)
        (is-eq claim-type CLAIM-TRAVEL-CANCELLATION)
        (is-eq claim-type CLAIM-LIFE-DEATH)
    )
)

;; Calculate claim priority based on type and amount
(define-private (calculate-claim-priority (claim-type uint) (amount uint))
    (if (or (is-eq claim-type CLAIM-HEALTH-EMERGENCY) (is-eq claim-type CLAIM-LIFE-DEATH))
        PRIORITY-CRITICAL
        (if (> amount u100000)
            PRIORITY-HIGH
            (if (> amount u10000)
                PRIORITY-MEDIUM
                PRIORITY-LOW
            )
        )
    )
)

;; Check if claim is eligible for auto-approval
(define-private (is-eligible-for-auto-approval (claim {claimant: principal, policy-id: uint, claim-type: uint, claim-amount: uint, incident-date: uint, claim-date: uint, status: uint, priority: uint, evidence-hash: (string-ascii 100), description: (string-ascii 500), decision-reason: (string-ascii 300), processed-by: (optional principal), processed-at: (optional uint), payout-amount: uint, investigation-notes: (string-ascii 1000)}))
    (and
        (<= (get claim-amount claim) (var-get max-auto-approval-amount))
        (not (detect-potential-fraud claim))
        (is-eq (get priority claim) PRIORITY-LOW)
    )
)

;; Detect potential fraud patterns
(define-private (detect-potential-fraud (claim {claimant: principal, policy-id: uint, claim-type: uint, claim-amount: uint, incident-date: uint, claim-date: uint, status: uint, priority: uint, evidence-hash: (string-ascii 100), description: (string-ascii 500), decision-reason: (string-ascii 300), processed-by: (optional principal), processed-at: (optional uint), payout-amount: uint, investigation-notes: (string-ascii 1000)}))
    (let (
        (claimant-hist (default-to {total-claims: u0, total-amount: u0, last-claim-date: u0, suspicious-activity: false} (map-get? claimant-history (get claimant claim))))
        (days-since-last (/ (- (get claim-date claim) (get last-claim-date claimant-hist)) u86400))
    )
        (or
            ;; Multiple claims in short time
            (and (> (get total-claims claimant-hist) u2) (< days-since-last u30))
            ;; Unusually high claim amount
            (> (get claim-amount claim) u500000)
            ;; Previous suspicious activity
            (get suspicious-activity claimant-hist)
        )
    )
)

;; Check for duplicate claims
(define-private (has-duplicate-claim (claimant principal) (policy-id uint) (incident-date uint))
    ;; Simplified check - in production would scan existing claims
    false
)

;; Update claimant history
(define-private (update-claimant-history (claimant principal) (amount uint) (claim-date uint))
    (let (
        (current-hist (default-to {total-claims: u0, total-amount: u0, last-claim-date: u0, suspicious-activity: false} (map-get? claimant-history claimant)))
    )
        (map-set claimant-history claimant {
            total-claims: (+ (get total-claims current-hist) u1),
            total-amount: (+ (get total-amount current-hist) amount),
            last-claim-date: claim-date,
            suspicious-activity: (get suspicious-activity current-hist)
        })
    )
)

;; Validate coverage limits
(define-private (validate-coverage-limit (policy-id uint) (claim-amount uint))
    ;; This would integrate with policy-manager contract
    ;; For now, return true as placeholder
    true
)

;; Check if claim is eligible for auto-approval (public helper)
(define-private (auto-approval-eligible? (claim-id uint))
    (match (map-get? claims claim-id)
        claim (<= (get claim-amount claim) (var-get max-auto-approval-amount))
        false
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

