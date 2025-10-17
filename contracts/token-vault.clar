;; CowShield Token Vault Contract
;; Manages insurance pool funds, deposits, withdrawals, and claim payouts

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u200))
(define-constant ERR-NOT-FOUND (err u201))
(define-constant ERR-UNAUTHORIZED (err u202))
(define-constant ERR-INVALID-AMOUNT (err u203))
(define-constant ERR-INSUFFICIENT-BALANCE (err u204))
(define-constant ERR-INSUFFICIENT-POOL (err u205))
(define-constant ERR-WITHDRAWAL-LOCKED (err u206))
(define-constant ERR-INVALID-RECIPIENT (err u207))
(define-constant ERR-PAYOUT-FAILED (err u208))
(define-constant ERR-RESERVE-VIOLATION (err u209))
(define-constant ERR-DEPOSIT-LIMIT (err u210))
(define-constant ERR-INVALID-YIELD-RATE (err u211))

;; Pool configuration constants
(define-constant MIN-DEPOSIT u1000000) ;; 1 STX minimum deposit
(define-constant MIN-POOL-RESERVE u50000000) ;; 50 STX minimum reserve
(define-constant MAX-SINGLE-PAYOUT u100000000) ;; 100 STX max single payout
(define-constant WITHDRAWAL-LOCK-PERIOD u4320) ;; ~30 days lock period
(define-constant YIELD-RATE-BASIS-POINTS u500) ;; 5% annual yield

;; Pool participation constants
(define-constant POOL-SHARE-PRECISION u1000000) ;; 6 decimal precision for shares
(define-constant MAX-POOL-PARTICIPANTS u1000)
(define-constant MIN-PARTICIPATION-BLOCKS u1440) ;; ~10 days minimum participation

;; Data Variables
(define-data-var total-pool-balance uint u0)
(define-data-var total-reserves uint u0)
(define-data-var total-shares uint u0)
(define-data-var total-participants uint u0)
(define-data-var total-deposits uint u0)
(define-data-var total-withdrawals uint u0)
(define-data-var total-payouts uint u0)
(define-data-var pool-inception-block uint u0)
(define-data-var next-deposit-id uint u1)
(define-data-var next-payout-id uint u1)

;; Pool management variables
(define-data-var emergency-shutdown bool false)
(define-data-var yield-distribution-enabled bool true)
(define-data-var last-yield-distribution uint u0)

;; Data Maps

;; User balances and shares
(define-map user-balances principal {
  deposited: uint,
  shares: uint,
  earned-yield: uint,
  last-deposit: uint,
  last-withdrawal: uint,
  withdrawal-locked-until: uint,
  total-deposits: uint,
  total-withdrawals: uint
})

;; Deposit history
(define-map deposits uint {
  depositor: principal,
  amount: uint,
  shares-issued: uint,
  deposited-at: uint,
  share-price: uint
})

;; Withdrawal requests
(define-map withdrawal-requests principal {
  amount: uint,
  requested-at: uint,
  processed: bool,
  shares-to-burn: uint
})

;; Payout records
(define-map payouts uint {
  recipient: principal,
  amount: uint,
  claim-id: uint,
  policy-id: uint,
  paid-at: uint,
  authorized-by: principal
})

;; Pool statistics
(define-map pool-daily-stats uint {
  date-block: uint,
  total-balance: uint,
  total-shares: uint,
  participants: uint,
  deposits: uint,
  withdrawals: uint,
  payouts: uint
})

;; Yield distribution tracking
(define-map yield-distributions uint {
  distributed-at: uint,
  total-yield: uint,
  participants: uint,
  share-price-before: uint,
  share-price-after: uint
})

;; Authorized payout addresses (for insurance manager integration)
(define-map authorized-payers principal bool)

;; Public Functions

;; Initialize pool (one-time setup)
(define-public (initialize-pool)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (is-eq (var-get pool-inception-block) u0) ERR-UNAUTHORIZED)
    
    (var-set pool-inception-block stacks-block-height)
    (var-set last-yield-distribution stacks-block-height)
    
    ;; Authorize the contract owner as initial payer
    (map-set authorized-payers CONTRACT-OWNER true)
    
    (ok true)
  )
)

;; Deposit tokens to the insurance pool
(define-public (deposit-tokens (amount uint))
  (let (
    (current-balance (get-user-balance tx-sender))
    (deposit-id (var-get next-deposit-id))
    (current-share-price (calculate-share-price))
    (shares-to-issue (calculate-shares-for-deposit amount current-share-price))
    (current-block stacks-block-height)
  )
    ;; Validate deposit
    (asserts! (not (var-get emergency-shutdown)) ERR-UNAUTHORIZED)
    (asserts! (>= amount MIN-DEPOSIT) ERR-INVALID-AMOUNT)
    (asserts! (< (var-get total-participants) MAX-POOL-PARTICIPANTS) ERR-DEPOSIT-LIMIT)
    
    ;; Process STX deposit
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Create deposit record
    (map-set deposits deposit-id {
      depositor: tx-sender,
      amount: amount,
      shares-issued: shares-to-issue,
      deposited-at: current-block,
      share-price: current-share-price
    })
    
    ;; Update user balance
    (let ((is-new-user (is-eq (get deposited current-balance) u0)))
      (map-set user-balances tx-sender {
        deposited: (+ (get deposited current-balance) amount),
        shares: (+ (get shares current-balance) shares-to-issue),
        earned-yield: (get earned-yield current-balance),
        last-deposit: current-block,
        last-withdrawal: (get last-withdrawal current-balance),
        withdrawal-locked-until: (+ current-block WITHDRAWAL-LOCK-PERIOD),
        total-deposits: (+ (get total-deposits current-balance) amount),
        total-withdrawals: (get total-withdrawals current-balance)
      })
      
      ;; Increment participant count for new users
      (if is-new-user
        (var-set total-participants (+ (var-get total-participants) u1))
        true
      )
    )
    
    ;; Update pool totals
    (var-set total-pool-balance (+ (var-get total-pool-balance) amount))
    (var-set total-shares (+ (var-get total-shares) shares-to-issue))
    (var-set total-deposits (+ (var-get total-deposits) amount))
    (var-set next-deposit-id (+ deposit-id u1))
    
    (ok deposit-id)
  )
)

;; Request withdrawal from pool
(define-public (request-withdrawal (amount uint))
  (let (
    (user-balance (get-user-balance tx-sender))
    (current-share-price (calculate-share-price))
    (shares-to-burn (calculate-shares-for-withdrawal amount current-share-price))
    (current-block stacks-block-height)
  )
    ;; Validate withdrawal request
    (asserts! (not (var-get emergency-shutdown)) ERR-UNAUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= (get deposited user-balance) amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (>= (get shares user-balance) shares-to-burn) ERR-INSUFFICIENT-BALANCE)
    (asserts! (< current-block (get withdrawal-locked-until user-balance)) ERR-WITHDRAWAL-LOCKED)
    
    ;; Check pool reserves
    (let ((remaining-balance (- (var-get total-pool-balance) amount)))
      (asserts! (>= remaining-balance MIN-POOL-RESERVE) ERR-RESERVE-VIOLATION)
    )
    
    ;; Create withdrawal request
    (map-set withdrawal-requests tx-sender {
      amount: amount,
      requested-at: current-block,
      processed: false,
      shares-to-burn: shares-to-burn
    })
    
    (ok true)
  )
)

;; Process withdrawal (after lock period)
(define-public (process-withdrawal)
  (let (
    (withdrawal-request (unwrap! (map-get? withdrawal-requests tx-sender) ERR-NOT-FOUND))
    (user-balance (get-user-balance tx-sender))
    (current-block stacks-block-height)
    (amount (get amount withdrawal-request))
    (shares-to-burn (get shares-to-burn withdrawal-request))
  )
    ;; Validate withdrawal processing
    (asserts! (not (get processed withdrawal-request)) ERR-UNAUTHORIZED)
    (asserts! (>= current-block (+ (get requested-at withdrawal-request) MIN-PARTICIPATION-BLOCKS)) ERR-WITHDRAWAL-LOCKED)
    
    ;; Process STX withdrawal
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    
    ;; Update user balance
    (map-set user-balances tx-sender {
      deposited: (- (get deposited user-balance) amount),
      shares: (- (get shares user-balance) shares-to-burn),
      earned-yield: (get earned-yield user-balance),
      last-deposit: (get last-deposit user-balance),
      last-withdrawal: current-block,
      withdrawal-locked-until: (get withdrawal-locked-until user-balance),
      total-deposits: (get total-deposits user-balance),
      total-withdrawals: (+ (get total-withdrawals user-balance) amount)
    })
    
    ;; Mark withdrawal as processed
    (map-set withdrawal-requests tx-sender (merge withdrawal-request { processed: true }))
    
    ;; Update pool totals
    (var-set total-pool-balance (- (var-get total-pool-balance) amount))
    (var-set total-shares (- (var-get total-shares) shares-to-burn))
    (var-set total-withdrawals (+ (var-get total-withdrawals) amount))
    
    ;; Check if user has no more deposits
    (if (is-eq (- (get deposited user-balance) amount) u0)
      (var-set total-participants (- (var-get total-participants) u1))
      true
    )
    
    (ok amount)
  )
)

;; Process claim payout (authorized payers only)
(define-public (process-payout (recipient principal) (amount uint) (claim-id uint) (policy-id uint))
  (let (
    (payout-id (var-get next-payout-id))
    (current-block stacks-block-height)
  )
    ;; Validate payout authorization
    (asserts! (default-to false (map-get? authorized-payers tx-sender)) ERR-UNAUTHORIZED)
    (asserts! (not (var-get emergency-shutdown)) ERR-UNAUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= amount MAX-SINGLE-PAYOUT) ERR-INVALID-AMOUNT)
    (asserts! (>= (var-get total-pool-balance) amount) ERR-INSUFFICIENT-POOL)
    
    ;; Check pool reserves after payout
    (let ((remaining-balance (- (var-get total-pool-balance) amount)))
      (asserts! (>= remaining-balance MIN-POOL-RESERVE) ERR-RESERVE-VIOLATION)
    )
    
    ;; Process STX payout
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    
    ;; Record payout
    (map-set payouts payout-id {
      recipient: recipient,
      amount: amount,
      claim-id: claim-id,
      policy-id: policy-id,
      paid-at: current-block,
      authorized-by: tx-sender
    })
    
    ;; Update pool totals
    (var-set total-pool-balance (- (var-get total-pool-balance) amount))
    (var-set total-payouts (+ (var-get total-payouts) amount))
    (var-set next-payout-id (+ payout-id u1))
    
    (ok payout-id)
  )
)

;; Distribute yield to pool participants
(define-public (distribute-yield)
  (let (
    (current-block stacks-block-height)
    (blocks-since-last (- current-block (var-get last-yield-distribution)))
    (yield-amount (calculate-yield-amount blocks-since-last))
  )
    ;; Only contract owner can distribute yield
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (var-get yield-distribution-enabled) ERR-UNAUTHORIZED)
    (asserts! (> yield-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> blocks-since-last u1440) ERR-UNAUTHORIZED) ;; At least 10 days between distributions
    
    ;; Add yield to pool balance
    (var-set total-pool-balance (+ (var-get total-pool-balance) yield-amount))
    (var-set last-yield-distribution current-block)
    
    (ok yield-amount)
  )
)

;; Admin Functions

;; Authorize address for payouts
(define-public (authorize-payer (payer principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (map-set authorized-payers payer true)
    (ok true)
  )
)

;; Revoke payer authorization
(define-public (revoke-payer (payer principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (map-set authorized-payers payer false)
    (ok true)
  )
)

;; Emergency shutdown toggle
(define-public (toggle-emergency-shutdown)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (var-set emergency-shutdown (not (var-get emergency-shutdown)))
    (ok (var-get emergency-shutdown))
  )
)

;; Read-only Functions

;; Get pool statistics
(define-read-only (get-pool-stats)
  {
    total-balance: (var-get total-pool-balance),
    total-reserves: (var-get total-reserves),
    total-shares: (var-get total-shares),
    total-participants: (var-get total-participants),
    total-deposits: (var-get total-deposits),
    total-withdrawals: (var-get total-withdrawals),
    total-payouts: (var-get total-payouts),
    share-price: (calculate-share-price),
    emergency-shutdown: (var-get emergency-shutdown)
  }
)

;; Get user balance information
(define-read-only (get-user-balance (user principal))
  (default-to {
    deposited: u0,
    shares: u0,
    earned-yield: u0,
    last-deposit: u0,
    last-withdrawal: u0,
    withdrawal-locked-until: u0,
    total-deposits: u0,
    total-withdrawals: u0
  } (map-get? user-balances user))
)

;; Get deposit information
(define-read-only (get-deposit-info (deposit-id uint))
  (map-get? deposits deposit-id)
)

;; Get payout information
(define-read-only (get-payout-info (payout-id uint))
  (map-get? payouts payout-id)
)

;; Check if address is authorized payer
(define-read-only (is-authorized-payer (payer principal))
  (default-to false (map-get? authorized-payers payer))
)

;; Get withdrawal request
(define-read-only (get-withdrawal-request (user principal))
  (map-get? withdrawal-requests user)
)

;; Calculate user's current value
(define-read-only (calculate-user-value (user principal))
  (let (
    (user-balance (get-user-balance user))
    (current-share-price (calculate-share-price))
  )
    (/ (* (get shares user-balance) current-share-price) POOL-SHARE-PRECISION)
  )
)

;; Check pool health
(define-read-only (get-pool-health)
  (let (
    (balance (var-get total-pool-balance))
    (reserves (var-get total-reserves))
  )
    {
      healthy: (>= balance MIN-POOL-RESERVE),
      reserve-ratio: (if (> balance u0) (/ (* reserves u100) balance) u0),
      utilization: (if (> balance u0) (/ (* (var-get total-payouts) u100) balance) u0)
    }
  )
)

;; Private Functions

;; Calculate current share price
(define-private (calculate-share-price)
  (let (
    (pool-balance (var-get total-pool-balance))
    (pool-shares (var-get total-shares))
  )
    (if (is-eq pool-shares u0)
      POOL-SHARE-PRECISION
      (/ (* pool-balance POOL-SHARE-PRECISION) pool-shares)
    )
  )
)

;; Calculate shares for deposit amount
(define-private (calculate-shares-for-deposit (amount uint) (share-price uint))
  (if (is-eq share-price u0)
    amount
    (/ (* amount POOL-SHARE-PRECISION) share-price)
  )
)

;; Calculate shares for withdrawal amount  
(define-private (calculate-shares-for-withdrawal (amount uint) (share-price uint))
  (if (is-eq share-price u0)
    amount
    (/ (* amount POOL-SHARE-PRECISION) share-price)
  )
)

;; Calculate yield amount based on time elapsed
(define-private (calculate-yield-amount (blocks-elapsed uint))
  (let (
    (pool-balance (var-get total-pool-balance))
    (annual-blocks u52560) ;; ~1 year in blocks
    (yield-rate YIELD-RATE-BASIS-POINTS)
  )
    (/ (* (* pool-balance yield-rate) blocks-elapsed) (* annual-blocks u10000))
  )
)

