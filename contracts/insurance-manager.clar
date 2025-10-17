;; CowShield Insurance Manager Contract
;; Manages livestock insurance policies, premium payments, and claim processing

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-UNAUTHORIZED (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-POLICY-EXPIRED (err u104))
(define-constant ERR-POLICY-INACTIVE (err u105))
(define-constant ERR-INSUFFICIENT-PREMIUM (err u106))
(define-constant ERR-CLAIM-ALREADY-EXISTS (err u107))
(define-constant ERR-CLAIM-NOT-FOUND (err u108))
(define-constant ERR-INVALID-LIVESTOCK-TYPE (err u109))
(define-constant ERR-CLAIM-ALREADY-PROCESSED (err u110))
(define-constant ERR-INVALID-COVERAGE (err u111))

;; Policy status constants
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-EXPIRED u2)
(define-constant STATUS-CANCELLED u3)
(define-constant STATUS-CLAIMED u4)

;; Livestock type constants
(define-constant LIVESTOCK-COW u1)
(define-constant LIVESTOCK-SHEEP u2)
(define-constant LIVESTOCK-GOAT u3)
(define-constant LIVESTOCK-PIG u4)
(define-constant LIVESTOCK-CHICKEN u5)

;; Premium rates per livestock type (in micro-STX per head per block)
(define-constant PREMIUM-RATE-COW u1000)
(define-constant PREMIUM-RATE-SHEEP u300)
(define-constant PREMIUM-RATE-GOAT u400)
(define-constant PREMIUM-RATE-PIG u600)
(define-constant PREMIUM-RATE-CHICKEN u50)

;; Coverage limits per livestock type (in micro-STX)
(define-constant MAX-COVERAGE-COW u10000000)  ;; 10 STX
(define-constant MAX-COVERAGE-SHEEP u3000000)  ;; 3 STX
(define-constant MAX-COVERAGE-GOAT u4000000)   ;; 4 STX
(define-constant MAX-COVERAGE-PIG u6000000)    ;; 6 STX
(define-constant MAX-COVERAGE-CHICKEN u500000) ;; 0.5 STX

;; Data Variables
(define-data-var next-policy-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-policies uint u0)
(define-data-var total-claims uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var total-claims-paid uint u0)

;; Data Maps
;; Policy structure
(define-map policies uint {
  owner: principal,
  livestock-type: uint,
  livestock-count: uint,
  coverage-per-head: uint,
  total-coverage: uint,
  premium-rate: uint,
  created-at: uint,
  expires-at: uint,
  last-premium-paid: uint,
  status: uint,
  premiums-paid: uint
})

;; Claim structure
(define-map claims uint {
  policy-id: uint,
  claimant: principal,
  loss-amount: uint,
  evidence-hash: (buff 32),
  submitted-at: uint,
  processed-at: uint,
  approved-amount: uint,
  status: uint,
  processor: (optional principal)
})

;; User policy tracking
(define-map user-policies principal (list 100 uint))

;; Premium payment tracking
(define-map premium-payments { policy-id: uint, payment-id: uint } {
  amount: uint,
  paid-at: uint,
  covers-until: uint
})

;; Policy statistics
(define-map policy-stats uint {
  total-premiums: uint,
  total-claims: uint,
  claims-count: uint
})

;; Public Functions

;; Create a new insurance policy
(define-public (create-policy (livestock-type uint) (livestock-count uint) (coverage-per-head uint))
  (let (
    (policy-id (var-get next-policy-id))
    (premium-rate (get-premium-rate livestock-type))
    (max-coverage (get-max-coverage livestock-type))
    (total-coverage (* livestock-count coverage-per-head))
    (current-block stacks-block-height)
    (expires-at (+ current-block u4320)) ;; ~30 days
  )
    ;; Validate inputs
    (asserts! (is-valid-livestock-type livestock-type) ERR-INVALID-LIVESTOCK-TYPE)
    (asserts! (> livestock-count u0) ERR-INVALID-AMOUNT)
    (asserts! (> coverage-per-head u0) ERR-INVALID-AMOUNT)
    (asserts! (<= coverage-per-head max-coverage) ERR-INVALID-COVERAGE)
    
    ;; Create policy
    (map-set policies policy-id {
      owner: tx-sender,
      livestock-type: livestock-type,
      livestock-count: livestock-count,
      coverage-per-head: coverage-per-head,
      total-coverage: total-coverage,
      premium-rate: premium-rate,
      created-at: current-block,
      expires-at: expires-at,
      last-premium-paid: u0,
      status: STATUS-ACTIVE,
      premiums-paid: u0
    })
    
    ;; Initialize policy stats
    (map-set policy-stats policy-id {
      total-premiums: u0,
      total-claims: u0,
      claims-count: u0
    })
    
    ;; Update user policies list
    (let ((current-policies (default-to (list) (map-get? user-policies tx-sender))))
      (map-set user-policies tx-sender (unwrap! (as-max-len? (append current-policies policy-id) u100) ERR-INVALID-AMOUNT))
    )
    
    ;; Update global counters
    (var-set next-policy-id (+ policy-id u1))
    (var-set total-policies (+ (var-get total-policies) u1))
    
    (ok policy-id)
  )
)

;; Pay premium for a policy
(define-public (pay-premium (policy-id uint) (amount uint))
  (let (
    (policy (unwrap! (map-get? policies policy-id) ERR-NOT-FOUND))
    (current-block stacks-block-height)
    (required-premium (* (get premium-rate policy) (get livestock-count policy)))
    (coverage-blocks u1440) ;; ~10 days coverage per premium payment
    (new-expiry (+ current-block coverage-blocks))
  )
    ;; Validate policy and payment
    (asserts! (is-eq tx-sender (get owner policy)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-INACTIVE)
    (asserts! (>= amount required-premium) ERR-INSUFFICIENT-PREMIUM)
    
    ;; Process STX payment (simplified - would integrate with token-vault in practice)
    (try! (stx-transfer? amount tx-sender CONTRACT-OWNER))
    
    ;; Update policy with payment info
    (map-set policies policy-id (merge policy {
      last-premium-paid: current-block,
      expires-at: new-expiry,
      premiums-paid: (+ (get premiums-paid policy) amount)
    }))
    
    ;; Update policy stats
    (let ((stats (default-to { total-premiums: u0, total-claims: u0, claims-count: u0 } (map-get? policy-stats policy-id))))
      (map-set policy-stats policy-id (merge stats {
        total-premiums: (+ (get total-premiums stats) amount)
      }))
    )
    
    ;; Update global premium counter
    (var-set total-premiums-collected (+ (var-get total-premiums-collected) amount))
    
    (ok true)
  )
)

;; Submit an insurance claim
(define-public (submit-claim (policy-id uint) (loss-amount uint) (evidence-hash (buff 32)))
  (let (
    (policy (unwrap! (map-get? policies policy-id) ERR-NOT-FOUND))
    (claim-id (var-get next-claim-id))
    (current-block stacks-block-height)
  )
    ;; Validate claim submission
    (asserts! (is-eq tx-sender (get owner policy)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-INACTIVE)
    (asserts! (< current-block (get expires-at policy)) ERR-POLICY-EXPIRED)
    (asserts! (> loss-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= loss-amount (get total-coverage policy)) ERR-INVALID-AMOUNT)
    
    ;; Create claim record
    (map-set claims claim-id {
      policy-id: policy-id,
      claimant: tx-sender,
      loss-amount: loss-amount,
      evidence-hash: evidence-hash,
      submitted-at: current-block,
      processed-at: u0,
      approved-amount: u0,
      status: u0, ;; 0 = pending, 1 = approved, 2 = rejected
      processor: none
    })
    
    ;; Update global claim counter
    (var-set next-claim-id (+ claim-id u1))
    (var-set total-claims (+ (var-get total-claims) u1))
    
    (ok claim-id)
  )
)

;; Approve or reject a claim (admin function)
(define-public (process-claim (claim-id uint) (approved bool) (approved-amount uint))
  (let (
    (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
    (policy (unwrap! (map-get? policies (get policy-id claim)) ERR-NOT-FOUND))
    (current-block stacks-block-height)
    (claim-status (if approved u1 u2))
  )
    ;; Only contract owner can process claims
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (is-eq (get status claim) u0) ERR-CLAIM-ALREADY-PROCESSED)
    
    ;; Validate approved amount if claim is approved
    (if approved
      (begin
        (asserts! (<= approved-amount (get loss-amount claim)) ERR-INVALID-AMOUNT)
        (asserts! (<= approved-amount (get total-coverage policy)) ERR-INVALID-AMOUNT)
        
        ;; Update policy status if full claim
        (if (is-eq approved-amount (get total-coverage policy))
          (map-set policies (get policy-id claim) (merge policy { status: STATUS-CLAIMED }))
          true
        )
        
        ;; Update global claims paid
        (var-set total-claims-paid (+ (var-get total-claims-paid) approved-amount))
      )
      true
    )
    
    ;; Update claim record
    (map-set claims claim-id (merge claim {
      processed-at: current-block,
      approved-amount: (if approved approved-amount u0),
      status: claim-status,
      processor: (some tx-sender)
    }))
    
    ;; Update policy stats
    (let (
      (policy-id (get policy-id claim))
      (stats (default-to { total-premiums: u0, total-claims: u0, claims-count: u0 } (map-get? policy-stats policy-id)))
    )
      (map-set policy-stats policy-id (merge stats {
        total-claims: (+ (get total-claims stats) (if approved approved-amount u0)),
        claims-count: (+ (get claims-count stats) u1)
      }))
    )
    
    (ok approved)
  )
)

;; Cancel a policy (owner only)
(define-public (cancel-policy (policy-id uint))
  (let ((policy (unwrap! (map-get? policies policy-id) ERR-NOT-FOUND)))
    (asserts! (is-eq tx-sender (get owner policy)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-INACTIVE)
    
    (map-set policies policy-id (merge policy { status: STATUS-CANCELLED }))
    (ok true)
  )
)

;; Read-only Functions

;; Get policy details
(define-read-only (get-policy (policy-id uint))
  (map-get? policies policy-id)
)

;; Get claim details  
(define-read-only (get-claim (claim-id uint))
  (map-get? claims claim-id)
)

;; Get user's policies
(define-read-only (get-user-policies (user principal))
  (default-to (list) (map-get? user-policies user))
)

;; Get policy statistics
(define-read-only (get-policy-stats (policy-id uint))
  (map-get? policy-stats policy-id)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies),
    total-claims: (var-get total-claims),
    total-premiums-collected: (var-get total-premiums-collected),
    total-claims-paid: (var-get total-claims-paid)
  }
)

;; Check if policy is active and current
(define-read-only (is-policy-current (policy-id uint))
  (match (map-get? policies policy-id)
    policy (and 
            (is-eq (get status policy) STATUS-ACTIVE)
            (< stacks-block-height (get expires-at policy))
           )
    false
  )
)

;; Calculate premium for policy parameters
(define-read-only (calculate-premium (livestock-type uint) (livestock-count uint) (coverage-blocks uint))
  (let ((rate (get-premium-rate livestock-type)))
    (if (> rate u0)
      (ok (* (* rate livestock-count) coverage-blocks))
      ERR-INVALID-LIVESTOCK-TYPE
    )
  )
)

;; Private Functions

;; Get premium rate for livestock type
(define-private (get-premium-rate (livestock-type uint))
  (if (is-eq livestock-type LIVESTOCK-COW)
    PREMIUM-RATE-COW
    (if (is-eq livestock-type LIVESTOCK-SHEEP)
      PREMIUM-RATE-SHEEP
      (if (is-eq livestock-type LIVESTOCK-GOAT)
        PREMIUM-RATE-GOAT
        (if (is-eq livestock-type LIVESTOCK-PIG)
          PREMIUM-RATE-PIG
          (if (is-eq livestock-type LIVESTOCK-CHICKEN)
            PREMIUM-RATE-CHICKEN
            u0
          )
        )
      )
    )
  )
)

;; Get maximum coverage for livestock type
(define-private (get-max-coverage (livestock-type uint))
  (if (is-eq livestock-type LIVESTOCK-COW)
    MAX-COVERAGE-COW
    (if (is-eq livestock-type LIVESTOCK-SHEEP)
      MAX-COVERAGE-SHEEP
      (if (is-eq livestock-type LIVESTOCK-GOAT)
        MAX-COVERAGE-GOAT
        (if (is-eq livestock-type LIVESTOCK-PIG)
          MAX-COVERAGE-PIG
          (if (is-eq livestock-type LIVESTOCK-CHICKEN)
            MAX-COVERAGE-CHICKEN
            u0
          )
        )
      )
    )
  )
)

;; Validate livestock type
(define-private (is-valid-livestock-type (livestock-type uint))
  (or 
    (is-eq livestock-type LIVESTOCK-COW)
    (is-eq livestock-type LIVESTOCK-SHEEP)
    (is-eq livestock-type LIVESTOCK-GOAT)
    (is-eq livestock-type LIVESTOCK-PIG)
    (is-eq livestock-type LIVESTOCK-CHICKEN)
  )
)

