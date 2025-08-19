;; Collaborative Asset Vault
;; This contract implements a secure vault with collaborative approval capabilities.
;; The vault allows designating "trustees" who can collectively authorize transactions if the owner is unavailable.

;; Define fungible token trait
(define-trait token-trait
  (
    ;; Transfer from the caller to a new principal
    (transfer (uint principal principal (optional (buff 34))) (response bool uint))
    ;; Get the token balance of the specified principal
    (get-balance (principal) (response uint uint))
  )
)

;; Error codes
(define-constant ERR_ACCESS_DENIED (err u100))
(define-constant ERR_VAULT_INITIALIZED (err u101))
(define-constant ERR_VAULT_NOT_READY (err u102))
(define-constant ERR_TRUSTEE_EXISTS (err u103))
(define-constant ERR_TRUSTEE_NOT_FOUND (err u104))
(define-constant ERR_VOTE_IN_SESSION (err u105))
(define-constant ERR_NO_ACTIVE_VOTE (err u106))
(define-constant ERR_VOTE_SUBMITTED (err u107))
(define-constant ERR_VOTES_INSUFFICIENT (err u108))
(define-constant ERR_VOTE_DEADLINE_PASSED (err u109))
(define-constant ERR_BALANCE_TOO_LOW (err u110))
(define-constant ERR_INVALID_THRESHOLD (err u111))
(define-constant ERR_ZERO_ADDRESS (err u112))
(define-constant ERR_INVALID_VALUE (err u113))
(define-constant ERR_INVALID_ASSET (err u114))

;; Data variables

;; Owner of the vault
(define-data-var vault-owner principal tx-sender)

;; Whether the vault has been initialized
(define-data-var vault-ready bool false)

;; List of authorized trustees
(define-map trustees principal bool)

;; Total number of trustees
(define-data-var trustee-total uint u0)

;; Threshold percentage required for transactions (percentage 1-100)
(define-data-var vote-threshold uint u51)

;; Vote state
(define-data-var vote-in-progress bool false)
(define-data-var vote-initiator (optional principal) none)
(define-data-var vote-target (optional principal) none)
(define-data-var vote-expiry uint u0)
(define-map trustee-votes principal bool)
(define-data-var vote-tally uint u0)

;; Constants
(define-constant BLOCKS_PER_DAY u86400)
(define-constant VOTE_DURATION_DAYS u3)
(define-constant EMPTY_ADDRESS 'SP000000000000000000002Q6VF78)

;; Read-only functions

;; Check if caller is the owner
(define-read-only (is-vault-owner)
  (is-eq tx-sender (var-get vault-owner)))

;; Check if caller is an authorized trustee
(define-read-only (is-trustee (trustee principal))
  (default-to false (map-get? trustees trustee)))

;; Get vote threshold
(define-read-only (get-vote-threshold)
  (var-get vote-threshold))

;; Check if vote is active
(define-read-only (vote-details)
  {
    active: (var-get vote-in-progress),
    created-by: (var-get vote-initiator),
    beneficiary: (var-get vote-target),
    deadline: (var-get vote-expiry),
    current-votes: (var-get vote-tally),
    required-votes: (calculate-required-votes)
  })

;; Calculate required number of votes based on threshold
(define-read-only (calculate-required-votes)
  (let 
    (
      (total-trustees (var-get trustee-total))
      (threshold (var-get vote-threshold))
    )
    (if (is-eq total-trustees u0)
      u0
      (let
        (
          (required-raw (/ (* total-trustees threshold) u100))
          ;; Round up if there's a remainder
          (has-remainder (> (* required-raw u100) (* total-trustees threshold)))
        )
        (if has-remainder
          (+ required-raw u1)
          required-raw
        )
      )
    )
  ))

;; Get the number of all trustees
(define-read-only (get-trustee-total)
  (ok (var-get trustee-total)))

;; Check if a trustee has voted on current proposal
(define-read-only (has-voted (trustee principal))
  (default-to false (map-get? trustee-votes trustee)))

;; Public functions

;; Initialize the vault
(define-public (initialize-vault (new-owner principal) (initial-threshold uint))
  (begin
    ;; Check if already initialized
    (asserts! (not (var-get vault-ready)) ERR_VAULT_INITIALIZED)
    
    ;; Validate threshold
    (asserts! (and (>= initial-threshold u1) (<= initial-threshold u100)) ERR_INVALID_THRESHOLD)
    
    ;; Validate owner address
    (asserts! (not (is-eq new-owner EMPTY_ADDRESS)) ERR_ZERO_ADDRESS)
    
    ;; Set owner and mark as ready
    (var-set vault-owner new-owner)
    (var-set vote-threshold initial-threshold)
    (var-set vault-ready true)
    
    (ok true)))

;; Add a trustee - only owner can add trustees
(define-public (add-trustee (trustee principal))
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only owner can add trustees
    (asserts! (is-vault-owner) ERR_ACCESS_DENIED)
    
    ;; Validate trustee address
    (asserts! (not (is-eq trustee EMPTY_ADDRESS)) ERR_ZERO_ADDRESS)
    
    ;; Check if trustee already exists
    (asserts! (not (is-trustee trustee)) ERR_TRUSTEE_EXISTS)
    
    ;; Add trustee and increment count
    (map-set trustees trustee true)
    (var-set trustee-total (+ (var-get trustee-total) u1))
    
    (ok true)))

;; Remove a trustee - only owner can remove trustees
(define-public (remove-trustee (trustee principal))
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only owner can remove trustees
    (asserts! (is-vault-owner) ERR_ACCESS_DENIED)
    
    ;; Check that no vote is active
    (asserts! (not (var-get vote-in-progress)) ERR_VOTE_IN_SESSION)
    
    ;; Check if trustee exists
    (asserts! (is-trustee trustee) ERR_TRUSTEE_NOT_FOUND)
    
    ;; Remove trustee and decrement count
    (map-delete trustees trustee)
    (var-set trustee-total (- (var-get trustee-total) u1))
    
    (ok true)))

;; Change vote threshold - only owner can change
(define-public (set-vote-threshold (new-threshold uint))
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only owner can change threshold
    (asserts! (is-vault-owner) ERR_ACCESS_DENIED)
    
    ;; Validate threshold
    (asserts! (and (>= new-threshold u1) (<= new-threshold u100)) ERR_INVALID_THRESHOLD)
    
    ;; Set new threshold
    (var-set vote-threshold new-threshold)
    
    (ok true)))

;; Create a new vote - only trustees can create
(define-public (initiate-vote (beneficiary principal))
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only trustees can create votes
    (asserts! (is-trustee tx-sender) ERR_ACCESS_DENIED)
    
    ;; Check that no vote is active
    (asserts! (not (var-get vote-in-progress)) ERR_VOTE_IN_SESSION)
    
    ;; Validate beneficiary address
    (asserts! (not (is-eq beneficiary EMPTY_ADDRESS)) ERR_ZERO_ADDRESS)
    
    ;; Set vote state
    (var-set vote-in-progress true)
    (var-set vote-initiator (some tx-sender))
    (var-set vote-target (some beneficiary))
    (var-set vote-expiry (+ burn-block-height (* VOTE_DURATION_DAYS BLOCKS_PER_DAY)))
    
    ;; Clear previous votes
    (var-set vote-tally u0)
    
    ;; Add first vote
    (map-set trustee-votes tx-sender true)
    (var-set vote-tally (+ (var-get vote-tally) u1))
    
    (ok true)))

;; Cast vote on active proposal - only trustees can vote
(define-public (cast-vote)
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only trustees can vote
    (asserts! (is-trustee tx-sender) ERR_ACCESS_DENIED)
    
    ;; Check that a vote is active
    (asserts! (var-get vote-in-progress) ERR_NO_ACTIVE_VOTE)
    
    ;; Check if trustee already voted
    (asserts! (not (has-voted tx-sender)) ERR_VOTE_SUBMITTED)
    
    ;; Check if vote period is still valid
    (asserts! (<= burn-block-height (var-get vote-expiry)) ERR_VOTE_DEADLINE_PASSED)
    
    ;; Add vote
    (map-set trustee-votes tx-sender true)
    (var-set vote-tally (+ (var-get vote-tally) u1))
    
    (ok true)))

;; Execute vote if threshold is met
(define-public (finalize-vote)
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Check that a vote is active
    (asserts! (var-get vote-in-progress) ERR_NO_ACTIVE_VOTE)
    
    ;; Check if vote period is still valid
    (asserts! (<= burn-block-height (var-get vote-expiry)) ERR_VOTE_DEADLINE_PASSED)
    
    ;; Check if enough votes
    (asserts! (>= (var-get vote-tally) (calculate-required-votes)) ERR_VOTES_INSUFFICIENT)
    
    ;; Get the target beneficiary and validate
    (let ((beneficiary (unwrap! (var-get vote-target) ERR_VAULT_NOT_READY)))
      ;; Double-check the beneficiary is valid (extra safety)
      (asserts! (not (is-eq beneficiary EMPTY_ADDRESS)) ERR_ZERO_ADDRESS)
      
      ;; Update owner
      (var-set vault-owner beneficiary)
      
      ;; Reset vote state
      (var-set vote-in-progress false)
      (var-set vote-initiator none)
      (var-set vote-target none)
      (var-set vote-tally u0)
    )
    
    (ok true)))

;; Cancel vote - only owner can cancel
(define-public (cancel-vote)
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only owner can cancel votes
    (asserts! (is-vault-owner) ERR_ACCESS_DENIED)
    
    ;; Check that a vote is active
    (asserts! (var-get vote-in-progress) ERR_NO_ACTIVE_VOTE)
    
    ;; Reset vote state
    (var-set vote-in-progress false)
    (var-set vote-initiator none)
    (var-set vote-target none)
    (var-set vote-tally u0)
    
    (ok true)))

;; Transfer tokens to another address - only owner can transfer
(define-public (transfer-tokens (token <token-trait>) (recipient principal) (amount uint))
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only owner can transfer
    (asserts! (is-vault-owner) ERR_ACCESS_DENIED)
    
    ;; Validate recipient and amount
    (asserts! (not (is-eq recipient EMPTY_ADDRESS)) ERR_ZERO_ADDRESS)
    (asserts! (> amount u0) ERR_INVALID_VALUE)
    
    ;; Transfer tokens
    (contract-call? token transfer amount tx-sender recipient none)
  ))

;; Transfer STX to another address - only owner can transfer
(define-public (transfer-stx (recipient principal) (amount uint))
  (begin
    ;; Check if contract is ready
    (asserts! (var-get vault-ready) ERR_VAULT_NOT_READY)
    
    ;; Only owner can transfer
    (asserts! (is-vault-owner) ERR_ACCESS_DENIED)
    
    ;; Validate recipient and amount
    (asserts! (not (is-eq recipient EMPTY_ADDRESS)) ERR_ZERO_ADDRESS)
    (asserts! (> amount u0) ERR_INVALID_VALUE)
    
    ;; Check if enough balance
    (asserts! (>= (stx-get-balance tx-sender) amount) ERR_BALANCE_TOO_LOW)
    
    ;; Transfer STX
    (stx-transfer? amount tx-sender recipient)
  ))

;; Get current owner
(define-read-only (get-vault-owner)
  (ok (var-get vault-owner)))