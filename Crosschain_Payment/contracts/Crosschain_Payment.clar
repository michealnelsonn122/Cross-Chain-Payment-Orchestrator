;; Cross-Chain Payment Orchestrator
;; A smart contract for managing cross-chain payments with escrow and relayer coordination

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-payment-expired (err u104))
(define-constant err-payment-completed (err u105))
(define-constant err-payment-not-expired (err u106))
(define-constant err-insufficient-balance (err u107))
(define-constant err-invalid-status (err u108))
(define-constant err-relayer-not-registered (err u109))
(define-constant err-invalid-proof (err u110))

;; Payment statuses
(define-constant status-pending u0)
(define-constant status-locked u1)
(define-constant status-completed u2)
(define-constant status-refunded u3)
(define-constant status-disputed u4)

;; Data Variables
(define-data-var payment-counter uint u0)
(define-data-var contract-paused bool false)
(define-data-var min-escrow-amount uint u1000000) ;; 1 STX minimum
(define-data-var relayer-fee-rate uint u100) ;; 1% = 100 basis points
(define-data-var dispute-window uint u86400) ;; 24 hours in seconds

;; Data Maps
(define-map payments uint {
    sender: principal,
    recipient: principal,
    amount: uint,
    target-chain: (string-ascii 32),
    target-address: (string-ascii 64),
    relayer: (optional principal),
    status: uint,
    created-at: uint,
    expires-at: uint,
    completion-proof: (optional (buff 256)),
    dispute-reason: (optional (string-ascii 256))
})

(define-map relayers principal {
    is-active: bool,
    stake-amount: uint,
    completed-payments: uint,
    disputed-payments: uint,
    reputation-score: uint
})

(define-map user-balances principal uint)

(define-map cross-chain-proofs (buff 256) {
    payment-id: uint,
    verified: bool,
    verifier: principal,
    timestamp: uint
})

;; Helper Functions

;; Get current timestamp (simulated using contract calls as proxy)
;; In production, this would use an oracle or burn block height with known genesis time
(define-private (get-current-timestamp)
    (+ u1640995200 (* (var-get payment-counter) u300))) ;; Simulate 5 minutes per payment as time progression

;; Calculate relayer fee
(define-private (calculate-relayer-fee (amount uint))
    (/ (* amount (var-get relayer-fee-rate)) u10000))

;; Validate payment expiration (using timestamp instead of block height)
(define-private (is-payment-expired (payment-id uint))
    (match (map-get? payments payment-id)
        payment (> (get-current-timestamp) (get expires-at payment))
        false))

;; Get next payment ID
(define-private (get-next-payment-id)
    (let ((current-id (var-get payment-counter)))
        (var-set payment-counter (+ current-id u1))
        current-id))

;; Public Functions

;; Initialize cross-chain payment
(define-public (initiate-payment 
    (recipient principal)
    (amount uint)
    (target-chain (string-ascii 32))
    (target-address (string-ascii 64))
    (duration-seconds uint))
    (let (
        (payment-id (get-next-payment-id))
        (current-time (get-current-timestamp))
        (expires-at (+ current-time duration-seconds))
        (sender-balance (default-to u0 (map-get? user-balances tx-sender)))
    )
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (>= amount (var-get min-escrow-amount)) err-invalid-amount)
    (asserts! (>= sender-balance amount) err-insufficient-balance)
    (asserts! (> duration-seconds u3600) err-invalid-amount) ;; Minimum 1 hour duration
    
    ;; Lock funds in escrow
    (map-set user-balances tx-sender (- sender-balance amount))
    
    ;; Create payment record
    (map-set payments payment-id {
        sender: tx-sender,
        recipient: recipient,
        amount: amount,
        target-chain: target-chain,
        target-address: target-address,
        relayer: none,
        status: status-pending,
        created-at: current-time,
        expires-at: expires-at,
        completion-proof: none,
        dispute-reason: none
    })
    
    (print {
        event: "payment-initiated",
        payment-id: payment-id,
        sender: tx-sender,
        recipient: recipient,
        amount: amount,
        target-chain: target-chain,
        expires-at: expires-at
    })
    
    (ok payment-id)))

;; Relayer claims payment for execution
(define-public (claim-payment (payment-id uint))
    (let ((payment (unwrap! (map-get? payments payment-id) err-not-found))
          (relayer-info (unwrap! (map-get? relayers tx-sender) err-relayer-not-registered)))
    
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (get is-active relayer-info) err-unauthorized)
    (asserts! (is-eq (get status payment) status-pending) err-invalid-status)
    (asserts! (not (is-payment-expired payment-id)) err-payment-expired)
    (asserts! (is-none (get relayer payment)) err-unauthorized)
    
    ;; Update payment with relayer assignment
    (map-set payments payment-id 
        (merge payment { 
            relayer: (some tx-sender), 
            status: status-locked 
        }))
    
    (print {
        event: "payment-claimed",
        payment-id: payment-id,
        relayer: tx-sender
    })
    
    (ok true)))

;; Submit proof of cross-chain execution
(define-public (submit-completion-proof 
    (payment-id uint) 
    (proof (buff 256)))
    (let ((payment (unwrap! (map-get? payments payment-id) err-not-found)))
    
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (is-eq (some tx-sender) (get relayer payment)) err-unauthorized)
    (asserts! (is-eq (get status payment) status-locked) err-invalid-status)
    (asserts! (not (is-payment-expired payment-id)) err-payment-expired)
    
    ;; Store proof for verification
    (map-set cross-chain-proofs proof {
        payment-id: payment-id,
        verified: false,
        verifier: tx-sender,
        timestamp: (get-current-timestamp)
    })
    
    ;; Update payment with proof
    (map-set payments payment-id 
        (merge payment { 
            completion-proof: (some proof),
            status: status-completed
        }))
    
    ;; Calculate and distribute fees
    (let ((relayer-fee (calculate-relayer-fee (get amount payment)))
          (recipient-amount (- (get amount payment) relayer-fee))
          (relayer-balance (default-to u0 (map-get? user-balances tx-sender)))
          (recipient-balance (default-to u0 (map-get? user-balances (get recipient payment)))))
        
        ;; Distribute payments
        (map-set user-balances tx-sender (+ relayer-balance relayer-fee))
        (map-set user-balances (get recipient payment) (+ recipient-balance recipient-amount))
        
        ;; Update relayer stats
        (match (map-get? relayers tx-sender)
            relayer-data (map-set relayers tx-sender 
                (merge relayer-data { 
                    completed-payments: (+ (get completed-payments relayer-data) u1),
                    reputation-score: (+ (get reputation-score relayer-data) u10)
                }))
            false)
        
        (print {
            event: "payment-completed",
            payment-id: payment-id,
            relayer: tx-sender,
            relayer-fee: relayer-fee,
            recipient-amount: recipient-amount
        })
        
        (ok true))))

;; Refund expired payment
(define-public (refund-payment (payment-id uint))
    (let ((payment (unwrap! (map-get? payments payment-id) err-not-found))
          (sender-balance (default-to u0 (map-get? user-balances (get sender payment)))))
    
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (or (is-eq tx-sender (get sender payment)) 
                  (is-eq tx-sender contract-owner)) err-unauthorized)
    (asserts! (is-payment-expired payment-id) err-payment-not-expired)
    (asserts! (not (is-eq (get status payment) status-completed)) err-payment-completed)
    (asserts! (not (is-eq (get status payment) status-refunded)) err-payment-completed)
    
    ;; Refund to original sender
    (map-set user-balances (get sender payment) (+ sender-balance (get amount payment)))
    
    ;; Update payment status
    (map-set payments payment-id 
        (merge payment { status: status-refunded }))
    
    ;; Penalize relayer if they claimed but didn't complete
    (match (get relayer payment)
        relayer-principal (match (map-get? relayers relayer-principal)
            relayer-data (map-set relayers relayer-principal
                (merge relayer-data { 
                    reputation-score: (if (> (get reputation-score relayer-data) u5)
                        (- (get reputation-score relayer-data) u5)
                        u0)
                }))
            false)
        false)
    
    (print {
        event: "payment-refunded",
        payment-id: payment-id,
        sender: (get sender payment),
        amount: (get amount payment)
    })
    
    (ok true)))

;; Dispute a payment
(define-public (dispute-payment 
    (payment-id uint) 
    (reason (string-ascii 256)))
    (let ((payment (unwrap! (map-get? payments payment-id) err-not-found)))
    
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (or (is-eq tx-sender (get sender payment))
                  (is-eq tx-sender (get recipient payment))) err-unauthorized)
    (asserts! (is-eq (get status payment) status-completed) err-invalid-status)
    (asserts! (<= (- (get-current-timestamp) 
                     (get created-at payment)) 
                  (var-get dispute-window)) err-payment-expired)
    
    ;; Update payment status to disputed
    (map-set payments payment-id 
        (merge payment { 
            status: status-disputed,
            dispute-reason: (some reason)
        }))
    
    ;; Update relayer dispute count
    (match (get relayer payment)
        relayer-principal (match (map-get? relayers relayer-principal)
            relayer-data (map-set relayers relayer-principal
                (merge relayer-data { 
                    disputed-payments: (+ (get disputed-payments relayer-data) u1),
                    reputation-score: (if (> (get reputation-score relayer-data) u3)
                        (- (get reputation-score relayer-data) u3)
                        u0)
                }))
            false)
        false)
    
    (print {
        event: "payment-disputed",
        payment-id: payment-id,
        disputer: tx-sender,
        reason: reason
    })
    
    (ok true)))

;; Register as a relayer
(define-public (register-relayer (stake-amount uint))
    (begin
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (>= stake-amount u5000000) err-invalid-amount) ;; 5 STX minimum stake
        (asserts! (>= (default-to u0 (map-get? user-balances tx-sender)) stake-amount) err-insufficient-balance)
        
        ;; Lock stake
        (map-set user-balances tx-sender 
            (- (default-to u0 (map-get? user-balances tx-sender)) stake-amount))
        
        ;; Register relayer
        (map-set relayers tx-sender {
            is-active: true,
            stake-amount: stake-amount,
            completed-payments: u0,
            disputed-payments: u0,
            reputation-score: u50
        })
        
        (print {
            event: "relayer-registered",
            relayer: tx-sender,
            stake-amount: stake-amount
        })
        
        (ok true)))

;; Deposit funds to user balance
(define-public (deposit (amount uint))
    (let ((current-balance (default-to u0 (map-get? user-balances tx-sender))))
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        
        ;; In a real implementation, this would involve STX transfer
        ;; For this example, we'll simulate balance increase
        (map-set user-balances tx-sender (+ current-balance amount))
        
        (print {
            event: "funds-deposited",
            user: tx-sender,
            amount: amount,
            new-balance: (+ current-balance amount)
        })
        
        (ok true)))

;; Withdraw funds from user balance
(define-public (withdraw (amount uint))
    (let ((current-balance (default-to u0 (map-get? user-balances tx-sender))))
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= current-balance amount) err-insufficient-balance)
        
        (map-set user-balances tx-sender (- current-balance amount))
        
        ;; In a real implementation, this would involve STX transfer to user
        
        (print {
            event: "funds-withdrawn",
            user: tx-sender,
            amount: amount,
            remaining-balance: (- current-balance amount)
        })
        
        (ok true)))

;; Read-only functions

;; Get payment details
(define-read-only (get-payment (payment-id uint))
    (map-get? payments payment-id))

;; Get relayer information
(define-read-only (get-relayer-info (relayer principal))
    (map-get? relayers relayer))

;; Get user balance
(define-read-only (get-user-balance (user principal))
    (default-to u0 (map-get? user-balances user)))

;; Get proof information
(define-read-only (get-proof-info (proof (buff 256)))
    (map-get? cross-chain-proofs proof))

;; Check if payment is expired
(define-read-only (check-payment-expired (payment-id uint))
    (is-payment-expired payment-id))

;; Get contract configuration
(define-read-only (get-contract-config)
    {
        min-escrow-amount: (var-get min-escrow-amount),
        relayer-fee-rate: (var-get relayer-fee-rate),
        dispute-window: (var-get dispute-window),
        is-paused: (var-get contract-paused)
    })

;; Admin functions (owner only)

;; Pause/unpause contract
(define-public (set-contract-paused (paused bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused paused)
        (print { event: "contract-pause-toggled", paused: paused })
        (ok true)))

;; Update minimum escrow amount
(define-public (set-min-escrow-amount (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set min-escrow-amount amount)
        (ok true)))

;; Update relayer fee rate
(define-public (set-relayer-fee-rate (rate uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= rate u1000) err-invalid-amount) ;; Max 10% fee
        (var-set relayer-fee-rate rate)
        (ok true)))

;; Resolve dispute (admin function)
(define-public (resolve-dispute 
    (payment-id uint) 
    (resolution-in-favor-of-relayer bool))
    (let ((payment (unwrap! (map-get? payments payment-id) err-not-found)))
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-eq (get status payment) status-disputed) err-invalid-status)
        
        (if resolution-in-favor-of-relayer
            ;; Restore relayer reputation
            (match (get relayer payment)
                relayer-principal (match (map-get? relayers relayer-principal)
                    relayer-data (map-set relayers relayer-principal
                        (merge relayer-data { 
                            disputed-payments: (- (get disputed-payments relayer-data) u1),
                            reputation-score: (+ (get reputation-score relayer-data) u5)
                        }))
                    false)
                false)
            ;; Penalize relayer further and refund recipient
            (let ((recipient-balance (default-to u0 (map-get? user-balances (get recipient payment)))))
                (map-set user-balances (get recipient payment) 
                    (+ recipient-balance (get amount payment)))
                (match (get relayer payment)
                    relayer-principal (match (map-get? relayers relayer-principal)
                        relayer-data (map-set relayers relayer-principal
                            (merge relayer-data { 
                                reputation-score: (if (> (get reputation-score relayer-data) u10)
                                    (- (get reputation-score relayer-data) u10)
                                    u0)
                            }))
                        false)
                    false)))
        
        ;; Mark as completed regardless of resolution
        (map-set payments payment-id 
            (merge payment { status: status-completed }))
        
        (print {
            event: "dispute-resolved",
            payment-id: payment-id,
            in-favor-of-relayer: resolution-in-favor-of-relayer
        })
        
        (ok true)))