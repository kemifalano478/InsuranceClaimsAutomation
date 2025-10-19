;; title: payout-distributor
;; version: 1.0.0
;; summary: Insurance Payout Distribution Smart Contract
;; description: Triggers instant payments for approved claims and manages fund distribution

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u3000))
(define-constant ERR-CLAIM-NOT-FOUND (err u3001))
(define-constant ERR-CLAIM-NOT-APPROVED (err u3002))
(define-constant ERR-INSUFFICIENT-FUNDS (err u3003))
(define-constant ERR-PAYOUT-ALREADY-MADE (err u3004))
(define-constant ERR-INVALID-RECIPIENT (err u3005))
(define-constant ERR-INVALID-AMOUNT (err u3006))
(define-constant ERR-TRANSFER-FAILED (err u3007))
(define-constant ERR-CONTRACT-PAUSED (err u3008))
(define-constant ERR-PAYOUT-EXPIRED (err u3009))
(define-constant ERR-BENEFICIARY-NOT-SET (err u3010))
(define-constant ERR-PARTIAL-PAYOUT-INVALID (err u3011))
(define-constant ERR-SCHEDULE-NOT-FOUND (err u3012))

;; Payout status constants
(define-constant PAYOUT-STATUS-PENDING u1)
(define-constant PAYOUT-STATUS-COMPLETED u2)
(define-constant PAYOUT-STATUS-FAILED u3)
(define-constant PAYOUT-STATUS-CANCELLED u4)
(define-constant PAYOUT-STATUS-SCHEDULED u5)
(define-constant PAYOUT-STATUS-PARTIAL u6)

;; Payout type constants
(define-constant PAYOUT-TYPE-LUMP-SUM u100)
(define-constant PAYOUT-TYPE-INSTALLMENT u200)
(define-constant PAYOUT-TYPE-ANNUITY u300)
(define-constant PAYOUT-TYPE-SPLIT u400)

;; Payment method constants
(define-constant METHOD-STX-TRANSFER u1)
(define-constant METHOD-TOKEN-TRANSFER u2)
(define-constant METHOD-ESCROW u3)

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Payout counter for unique IDs
(define-data-var payout-counter uint u0)

;; Total payouts processed
(define-data-var total-payouts uint u0)

;; Total amount distributed
(define-data-var total-amount-distributed uint u0)

;; Contract paused state
(define-data-var contract-paused bool false)

;; Contract fund balance for payouts
(define-data-var contract-balance uint u0)

;; Emergency fund reserve percentage (in basis points)
(define-data-var emergency-reserve-rate uint u500) ;; 5%

;; Maximum payout per transaction
(define-data-var max-payout-amount uint u1000000)

;; Payout processing fee (in basis points)
(define-data-var processing-fee-rate uint u50) ;; 0.5%

;; Payouts data structure
(define-map payouts uint {
    claim-id: uint,
    recipient: principal,
    beneficiary: (optional principal),
    payout-type: uint,
    total-amount: uint,
    amount-paid: uint,
    remaining-amount: uint,
    status: uint,
    payment-method: uint,
    scheduled-date: (optional uint),
    created-at: uint,
    completed-at: (optional uint),
    transaction-hash: (optional (string-ascii 100)),
    failure-reason: (string-ascii 200),
    installment-count: uint,
    installments-paid: uint
})

;; Installment schedule for recurring payouts
(define-map installment-schedule {
    payout-id: uint,
    installment-number: uint
} {
    amount: uint,
    due-date: uint,
    status: uint,
    paid-at: (optional uint),
    transaction-hash: (optional (string-ascii 100))
})

;; Beneficiary information for split payouts
(define-map beneficiary-splits {
    payout-id: uint,
    beneficiary: principal
} {
    percentage: uint,
    amount: uint,
    status: uint,
    paid-at: (optional uint)
})

;; Authorized payout managers
(define-map authorized-managers principal bool)

;; Payout approval requirements
(define-map approval-requirements uint {
    min-approvals: uint,
    required-approvers: (list 5 principal),
    current-approvals: uint,
    approvers: (list 5 principal)
})

;; Emergency withdrawal settings
(define-data-var emergency-withdrawal-enabled bool false)
(define-data-var emergency-contact principal tx-sender)

;; Process approved claim payout
(define-public (process-payout
    (claim-id uint)
    (recipient principal)
    (payout-amount uint)
    (payout-type uint)
    (payment-method uint)
)
    (let (
        (payout-id (+ (var-get payout-counter) u1))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        (processing-fee (calculate-processing-fee payout-amount))
        (net-amount (- payout-amount processing-fee))
    )
        (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
        (asserts! (is-authorized-manager tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (> payout-amount u0) ERR-INVALID-AMOUNT)
        (asserts! (<= payout-amount (var-get max-payout-amount)) ERR-INVALID-AMOUNT)
        (asserts! (is-valid-payout-type payout-type) ERR-INVALID-AMOUNT)
        
        ;; Validate claim is approved (would integrate with claims-processor)
        (asserts! (is-claim-approved claim-id) ERR-CLAIM-NOT-APPROVED)
        
        ;; Check if payout already exists for this claim
        (asserts! (not (payout-exists-for-claim claim-id)) ERR-PAYOUT-ALREADY-MADE)
        
        ;; Validate sufficient funds
        (asserts! (>= (var-get contract-balance) payout-amount) ERR-INSUFFICIENT-FUNDS)
        
        ;; Create payout record
        (map-set payouts payout-id {
            claim-id: claim-id,
            recipient: recipient,
            beneficiary: none,
            payout-type: payout-type,
            total-amount: payout-amount,
            amount-paid: u0,
            remaining-amount: payout-amount,
            status: PAYOUT-STATUS-PENDING,
            payment-method: payment-method,
            scheduled-date: none,
            created-at: current-time,
            completed-at: none,
            transaction-hash: none,
            failure-reason: "",
            installment-count: u0,
            installments-paid: u0
        })
        
        ;; Update counters
        (var-set payout-counter payout-id)
        (var-set total-payouts (+ (var-get total-payouts) u1))
        
        ;; Return the payout ID for all cases
        (ok payout-id)
    )
)

;; Execute immediate lump sum payout
(define-public (execute-lump-sum-payout (payout-id uint))
    (let (
        (payout (unwrap! (map-get? payouts payout-id) ERR-CLAIM-NOT-FOUND))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (is-eq (get status payout) PAYOUT-STATUS-PENDING) ERR-PAYOUT-ALREADY-MADE)
        (asserts! (is-eq (get payout-type payout) PAYOUT-TYPE-LUMP-SUM) ERR-PARTIAL-PAYOUT-INVALID)
        
        ;; Execute STX transfer
        (try! (as-contract (stx-transfer? (get total-amount payout) tx-sender (get recipient payout))))
        
        ;; Update payout status to completed
        (map-set payouts payout-id (merge payout {
            status: PAYOUT-STATUS-COMPLETED,
            amount-paid: (get total-amount payout),
            remaining-amount: u0,
            completed-at: (some current-time),
            transaction-hash: (some "stx-transfer-success")
        }))
        
        ;; Update contract balance and statistics
        (var-set contract-balance (- (var-get contract-balance) (get total-amount payout)))
        (var-set total-amount-distributed (+ (var-get total-amount-distributed) (get total-amount payout)))
        
        (ok true)
    )
)

;; Schedule installment payout
(define-public (schedule-installment-payout (payout-id uint))
    (let (
        (payout (unwrap! (map-get? payouts payout-id) ERR-CLAIM-NOT-FOUND))
        (installment-amount (/ (get total-amount payout) (get installment-count payout)))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (> (get installment-count payout) u0) ERR-PARTIAL-PAYOUT-INVALID)
        
        ;; Create installment schedule
        (create-installment-schedule payout-id (get total-amount payout) (get installment-count payout))
        
        ;; Update payout status
        (map-set payouts payout-id (merge payout {
            status: PAYOUT-STATUS-SCHEDULED
        }))
        
        (ok true)
    )
)

;; Process next installment payment
(define-public (process-installment (payout-id uint) (installment-number uint))
    (let (
        (payout (unwrap! (map-get? payouts payout-id) ERR-CLAIM-NOT-FOUND))
        (installment (unwrap! (map-get? installment-schedule {payout-id: payout-id, installment-number: installment-number}) ERR-SCHEDULE-NOT-FOUND))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (is-authorized-manager tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status installment) PAYOUT-STATUS-PENDING) ERR-PAYOUT-ALREADY-MADE)
        (asserts! (<= (get due-date installment) current-time) ERR-PAYOUT-EXPIRED)
        
        ;; Execute installment payment
        (try! (as-contract (stx-transfer? (get amount installment) tx-sender (get recipient payout))))
        
        ;; Update installment status
        (map-set installment-schedule 
            {payout-id: payout-id, installment-number: installment-number}
            (merge installment {
                status: PAYOUT-STATUS-COMPLETED,
                paid-at: (some current-time),
                transaction-hash: (some "installment-paid")
            })
        )
        
        ;; Update payout record
        (let ((new-amount-paid (+ (get amount-paid payout) (get amount installment)))
              (new-remaining (- (get remaining-amount payout) (get amount installment)))
              (new-installments-paid (+ (get installments-paid payout) u1)))
            
            (map-set payouts payout-id (merge payout {
                amount-paid: new-amount-paid,
                remaining-amount: new-remaining,
                installments-paid: new-installments-paid,
                status: (if (is-eq new-remaining u0) PAYOUT-STATUS-COMPLETED PAYOUT-STATUS-PARTIAL)
            }))
        )
        
        ;; Update contract statistics
        (var-set contract-balance (- (var-get contract-balance) (get amount installment)))
        (var-set total-amount-distributed (+ (var-get total-amount-distributed) (get amount installment)))
        
        (ok true)
    )
)

;; Setup split payout for multiple beneficiaries
(define-public (setup-split-payout
    (payout-id uint)
    (beneficiaries (list 5 {recipient: principal, percentage: uint}))
)
    (let (
        (payout (unwrap! (map-get? payouts payout-id) ERR-CLAIM-NOT-FOUND))
    )
        (asserts! (is-authorized-manager tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status payout) PAYOUT-STATUS-PENDING) ERR-PAYOUT-ALREADY-MADE)
        (asserts! (is-eq (get payout-type payout) PAYOUT-TYPE-SPLIT) ERR-PARTIAL-PAYOUT-INVALID)
        
        ;; Validate percentages sum to 100
        (asserts! (is-eq (calculate-total-percentage beneficiaries) u10000) ERR-INVALID-AMOUNT) ;; 100% in basis points
        
        ;; Create beneficiary split records
        (create-beneficiary-splits payout-id beneficiaries (get total-amount payout))
        
        ;; Update payout status
        (map-set payouts payout-id (merge payout {
            status: PAYOUT-STATUS-SCHEDULED
        }))
        
        (ok true)
    )
)

;; Fund contract for payouts
(define-public (fund-contract (amount uint))
    (begin
        (asserts! (> amount u0) ERR-INVALID-AMOUNT)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (var-set contract-balance (+ (var-get contract-balance) amount))
        (ok true)
    )
)

;; Emergency withdrawal (only owner)
(define-public (emergency-withdrawal (amount uint) (recipient principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (asserts! (var-get emergency-withdrawal-enabled) ERR-NOT-AUTHORIZED)
        (asserts! (<= amount (var-get contract-balance)) ERR-INSUFFICIENT-FUNDS)
        
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        (var-set contract-balance (- (var-get contract-balance) amount))
        (ok true)
    )
)

;; Add authorized manager (only owner)
(define-public (add-authorized-manager (manager principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (map-set authorized-managers manager true)
        (ok true)
    )
)

;; Remove authorized manager (only owner)
(define-public (remove-authorized-manager (manager principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (map-delete authorized-managers manager)
        (ok true)
    )
)

;; Get payout details
(define-read-only (get-payout (payout-id uint))
    (map-get? payouts payout-id)
)

;; Get installment details
(define-read-only (get-installment (payout-id uint) (installment-number uint))
    (map-get? installment-schedule {payout-id: payout-id, installment-number: installment-number})
)

;; Get contract balance
(define-read-only (get-contract-balance)
    (var-get contract-balance)
)

;; Get payout statistics
(define-read-only (get-payout-statistics)
    {
        total-payouts: (var-get total-payouts),
        total-distributed: (var-get total-amount-distributed),
        contract-balance: (var-get contract-balance),
        emergency-reserve: (/ (* (var-get contract-balance) (var-get emergency-reserve-rate)) u10000)
    }
)

;; Check if user is authorized manager
(define-read-only (is-authorized-manager (manager principal))
    (or
        (is-eq manager (var-get contract-owner))
        (default-to false (map-get? authorized-managers manager))
    )
)

;; Get contract settings
(define-read-only (get-contract-settings)
    {
        max-payout-amount: (var-get max-payout-amount),
        processing-fee-rate: (var-get processing-fee-rate),
        emergency-reserve-rate: (var-get emergency-reserve-rate),
        contract-paused: (var-get contract-paused),
        emergency-withdrawal-enabled: (var-get emergency-withdrawal-enabled)
    }
)

;; Calculate processing fee
(define-private (calculate-processing-fee (amount uint))
    (/ (* amount (var-get processing-fee-rate)) u10000)
)

;; Validate payout type
(define-private (is-valid-payout-type (payout-type uint))
    (or
        (is-eq payout-type PAYOUT-TYPE-LUMP-SUM)
        (is-eq payout-type PAYOUT-TYPE-INSTALLMENT)
        (is-eq payout-type PAYOUT-TYPE-ANNUITY)
        (is-eq payout-type PAYOUT-TYPE-SPLIT)
    )
)

;; Check if claim is approved (placeholder - would integrate with claims-processor)
(define-private (is-claim-approved (claim-id uint))
    ;; This would integrate with claims-processor contract
    ;; For now, return true as placeholder
    true
)

;; Check if payout already exists for claim
(define-private (payout-exists-for-claim (claim-id uint))
    ;; Simplified check - in production would scan all payouts
    false
)

;; Create installment schedule
(define-private (create-installment-schedule (payout-id uint) (total-amount uint) (installment-count uint))
    (let (
        (installment-amount (/ total-amount installment-count))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        ;; This would create multiple installment records
        ;; Simplified for demonstration
        (map-set installment-schedule
            {payout-id: payout-id, installment-number: u1}
            {
                amount: installment-amount,
                due-date: (+ current-time u2592000), ;; 30 days from now
                status: PAYOUT-STATUS-PENDING,
                paid-at: none,
                transaction-hash: none
            }
        )
    )
)

;; Create beneficiary splits
(define-private (create-beneficiary-splits 
    (payout-id uint)
    (beneficiaries (list 5 {recipient: principal, percentage: uint}))
    (total-amount uint)
)
    ;; This would create split records for each beneficiary
    ;; Simplified for demonstration
    true
)

;; Calculate total percentage from beneficiary list
(define-private (calculate-total-percentage (beneficiaries (list 5 {recipient: principal, percentage: uint})))
    ;; This would sum all percentages
    ;; Simplified for demonstration
    u10000 ;; 100% in basis points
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

;; Enable emergency withdrawal (only owner)
(define-public (enable-emergency-withdrawal)
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
        (var-set emergency-withdrawal-enabled true)
        (ok true)
    )
)

