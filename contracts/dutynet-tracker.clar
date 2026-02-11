;; DutyNet - Blockchain Import Duty Tracker
;; A comprehensive system to track import duties and prevent customs fraud

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-DECLARATION (err u101))
(define-constant ERR-DECLARATION-NOT-FOUND (err u102))
(define-constant ERR-DECLARATION-ALREADY-EXISTS (err u103))
(define-constant ERR-INVALID-VALUE (err u104))
(define-constant ERR-INVALID-QUANTITY (err u105))
(define-constant ERR-DUTY-NOT-CALCULATED (err u106))
(define-constant ERR-PAYMENT-INSUFFICIENT (err u107))
(define-constant ERR-ALREADY-PAID (err u108))
(define-constant ERR-NOT-APPROVED (err u109))
(define-constant ERR-ALREADY-APPROVED (err u110))
(define-constant ERR-AUTHORITY-NOT-FOUND (err u111))
(define-constant ERR-INVALID-STATUS (err u112))
(define-constant ERR-PENALTY-EXISTS (err u113))

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-DECLARATION-VALUE u1000000) ;; 10 STX minimum
(define-constant MAX-DECLARATION-VALUE u10000000000) ;; 100,000 STX maximum
(define-constant BASE-PROCESSING-FEE u100000) ;; 1 STX processing fee
(define-constant FRAUD-PENALTY-RATE u50) ;; 50% penalty on false declarations

;; Declaration status constants
(define-constant STATUS-SUBMITTED u1)
(define-constant STATUS-CALCULATED u2)
(define-constant STATUS-PAID u3)
(define-constant STATUS-APPROVED u4)
(define-constant STATUS-REJECTED u5)
(define-constant STATUS-UNDER-REVIEW u6)

;; Authority levels
(define-constant AUTHORITY-INSPECTOR u1)
(define-constant AUTHORITY-SUPERVISOR u2)
(define-constant AUTHORITY-MANAGER u3)

;; Data structures
(define-map import-declarations
  { declaration-id: (string-ascii 50) }
  {
    importer: principal,
    goods-description: (string-ascii 500),
    quantity: uint,
    declared-value: uint,
    hs-code: (string-ascii 20),
    origin-country: (string-ascii 50),
    submission-timestamp: uint,
    status: uint,
    calculated-duty: (optional uint),
    duty-rate: (optional uint),
    paid-amount: (optional uint),
    payment-timestamp: (optional uint),
    approved-by: (optional principal),
    approval-timestamp: (optional uint)
  }
)

(define-map customs-authorities
  { authority: principal }
  {
    name: (string-ascii 100),
    authority-level: uint,
    registration-timestamp: uint,
    active: bool,
    approvals-count: uint
  }
)

(define-map duty-payments
  { payment-id: uint }
  {
    declaration-id: (string-ascii 50),
    payer: principal,
    amount: uint,
    payment-timestamp: uint,
    verified: bool,
    processing-fee: uint
  }
)

(define-map audit-logs
  { log-id: uint }
  {
    declaration-id: (string-ascii 50),
    action: (string-ascii 100),
    actor: principal,
    timestamp: uint,
    details: (string-ascii 500)
  }
)

(define-map penalty-records
  { declaration-id: (string-ascii 50) }
  {
    penalty-amount: uint,
    reason: (string-ascii 500),
    imposed-by: principal,
    imposed-timestamp: uint,
    paid: bool
  }
)

(define-map country-duty-rates
  { country: (string-ascii 50), hs-code: (string-ascii 20) }
  { duty-rate: uint, last-updated: uint }
)

;; Data variables
(define-data-var next-payment-id uint u1)
(define-data-var next-log-id uint u1)
(define-data-var total-declarations uint u0)
(define-data-var total-duty-collected uint u0)
(define-data-var system-revenue uint u0)
(define-data-var fraud-cases uint u0)

;; Authority management functions
(define-public (register-authority 
  (authority principal)
  (name (string-ascii 100))
  (authority-level uint)
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= authority-level AUTHORITY-INSPECTOR) (<= authority-level AUTHORITY-MANAGER)) ERR-INVALID-VALUE)
    
    (map-set customs-authorities
      { authority: authority }
      {
        name: name,
        authority-level: authority-level,
        registration-timestamp: stacks-block-height,
        active: true,
        approvals-count: u0
      }
    )
    
    (create-audit-log
      "SYSTEM"
      "AUTHORITY_REGISTERED"
      tx-sender
      "Authority registered successfully"
    )
    
    (ok true)
  )
)

(define-public (deactivate-authority (authority principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    (match (map-get? customs-authorities { authority: authority })
      auth-data (begin
        (map-set customs-authorities
          { authority: authority }
          (merge auth-data { active: false })
        )
        (ok true)
      )
      ERR-AUTHORITY-NOT-FOUND
    )
  )
)

;; Declaration management functions
(define-public (submit-import-declaration
  (declaration-id (string-ascii 50))
  (goods-description (string-ascii 500))
  (quantity uint)
  (declared-value uint)
  (hs-code (string-ascii 20))
  (origin-country (string-ascii 50))
)
  (let
    (
      (existing-declaration (map-get? import-declarations { declaration-id: declaration-id }))
    )
    ;; Validate inputs
    (asserts! (is-none existing-declaration) ERR-DECLARATION-ALREADY-EXISTS)
    (asserts! (> quantity u0) ERR-INVALID-QUANTITY)
    (asserts! (and (>= declared-value MIN-DECLARATION-VALUE) (<= declared-value MAX-DECLARATION-VALUE)) ERR-INVALID-VALUE)
    
    ;; Create declaration record
    (map-set import-declarations
      { declaration-id: declaration-id }
      {
        importer: tx-sender,
        goods-description: goods-description,
        quantity: quantity,
        declared-value: declared-value,
        hs-code: hs-code,
        origin-country: origin-country,
        submission-timestamp: stacks-block-height,
        status: STATUS-SUBMITTED,
        calculated-duty: none,
        duty-rate: none,
        paid-amount: none,
        payment-timestamp: none,
        approved-by: none,
        approval-timestamp: none
      }
    )
    
    ;; Update system statistics
    (var-set total-declarations (+ (var-get total-declarations) u1))
    
    ;; Create audit log
    (create-audit-log
      declaration-id
      "DECLARATION_SUBMITTED"
      tx-sender
      "Declaration submitted for import"
    )
    
    (ok true)
  )
)

(define-public (calculate-duty
  (declaration-id (string-ascii 50))
  (duty-rate uint)
)
  (let
    (
      (declaration (unwrap! (map-get? import-declarations { declaration-id: declaration-id }) ERR-DECLARATION-NOT-FOUND))
    )
    ;; Validate authorization (only authorities can calculate duty)
    (asserts! (is-authorized-authority tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (<= duty-rate u100) ERR-INVALID-VALUE)
    (asserts! (is-eq (get status declaration) STATUS-SUBMITTED) ERR-INVALID-STATUS)
    
    (let
      (
        (declared-value (get declared-value declaration))
        (calculated-duty (/ (* declared-value duty-rate) u100))
      )
      
      ;; Update declaration with calculated duty
      (map-set import-declarations
        { declaration-id: declaration-id }
        (merge declaration {
          calculated-duty: (some calculated-duty),
          duty-rate: (some duty-rate),
          status: STATUS-CALCULATED
        })
      )
      
      ;; Store duty rate for future reference
      (map-set country-duty-rates
        { country: (get origin-country declaration), hs-code: (get hs-code declaration) }
        { duty-rate: duty-rate, last-updated: stacks-block-height }
      )
      
      ;; Create audit log
      (create-audit-log
        declaration-id
        "DUTY_CALCULATED"
        tx-sender
        "Duty calculated successfully"
      )
      
      (ok calculated-duty)
    )
  )
)

(define-public (pay-duty (declaration-id (string-ascii 50)))
  (let
    (
      (declaration (unwrap! (map-get? import-declarations { declaration-id: declaration-id }) ERR-DECLARATION-NOT-FOUND))
      (calculated-duty (unwrap! (get calculated-duty declaration) ERR-DUTY-NOT-CALCULATED))
      (payment-id (var-get next-payment-id))
      (total-payment (+ calculated-duty BASE-PROCESSING-FEE))
    )
    ;; Validate payment conditions
    (asserts! (is-eq (get importer declaration) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status declaration) STATUS-CALCULATED) ERR-INVALID-STATUS)
    (asserts! (is-none (get paid-amount declaration)) ERR-ALREADY-PAID)
    
    ;; Process STX payment
    (try! (stx-transfer? total-payment tx-sender (as-contract tx-sender)))
    
    ;; Update declaration with payment information
    (map-set import-declarations
      { declaration-id: declaration-id }
      (merge declaration {
        paid-amount: (some total-payment),
        payment-timestamp: (some stacks-block-height),
        status: STATUS-PAID
      })
    )
    
    ;; Create payment record
    (map-set duty-payments
      { payment-id: payment-id }
      {
        declaration-id: declaration-id,
        payer: tx-sender,
        amount: calculated-duty,
        payment-timestamp: stacks-block-height,
        verified: true,
        processing-fee: BASE-PROCESSING-FEE
      }
    )
    
    ;; Update system statistics
    (var-set next-payment-id (+ payment-id u1))
    (var-set total-duty-collected (+ (var-get total-duty-collected) calculated-duty))
    (var-set system-revenue (+ (var-get system-revenue) BASE-PROCESSING-FEE))
    
    ;; Create audit log
    (create-audit-log
      declaration-id
      "DUTY_PAID"
      tx-sender
      "Duty payment processed"
    )
    
    (ok total-payment)
  )
)

(define-public (approve-declaration (declaration-id (string-ascii 50)))
  (let
    (
      (declaration (unwrap! (map-get? import-declarations { declaration-id: declaration-id }) ERR-DECLARATION-NOT-FOUND))
      (authority-data (unwrap! (map-get? customs-authorities { authority: tx-sender }) ERR-NOT-AUTHORIZED))
    )
    ;; Validate authorization and conditions
    (asserts! (get active authority-data) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status declaration) STATUS-PAID) ERR-INVALID-STATUS)
    (asserts! (is-none (get approved-by declaration)) ERR-ALREADY-APPROVED)
    
    ;; Update declaration with approval
    (map-set import-declarations
      { declaration-id: declaration-id }
      (merge declaration {
        approved-by: (some tx-sender),
        approval-timestamp: (some stacks-block-height),
        status: STATUS-APPROVED
      })
    )
    
    ;; Update authority statistics
    (map-set customs-authorities
      { authority: tx-sender }
      (merge authority-data {
        approvals-count: (+ (get approvals-count authority-data) u1)
      })
    )
    
    ;; Create audit log
    (create-audit-log
      declaration-id
      "DECLARATION_APPROVED"
      tx-sender
      "Declaration approved by customs authority"
    )
    
    (ok true)
  )
)

(define-public (reject-declaration 
  (declaration-id (string-ascii 50))
  (reason (string-ascii 500))
)
  (let
    (
      (declaration (unwrap! (map-get? import-declarations { declaration-id: declaration-id }) ERR-DECLARATION-NOT-FOUND))
      (authority-data (unwrap! (map-get? customs-authorities { authority: tx-sender }) ERR-NOT-AUTHORIZED))
    )
    ;; Validate authorization
    (asserts! (get active authority-data) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get authority-level authority-data) AUTHORITY-SUPERVISOR) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status declaration) STATUS-APPROVED)) ERR-INVALID-STATUS)
    
    ;; Update declaration status
    (map-set import-declarations
      { declaration-id: declaration-id }
      (merge declaration { status: STATUS-REJECTED })
    )
    
    ;; Create audit log
    (create-audit-log
      declaration-id
      "DECLARATION_REJECTED"
      tx-sender
      "Declaration rejected by authority"
    )
    
    (ok true)
  )
)

(define-public (impose-penalty
  (declaration-id (string-ascii 50))
  (penalty-amount uint)
  (reason (string-ascii 500))
)
  (let
    (
      (declaration (unwrap! (map-get? import-declarations { declaration-id: declaration-id }) ERR-DECLARATION-NOT-FOUND))
      (authority-data (unwrap! (map-get? customs-authorities { authority: tx-sender }) ERR-NOT-AUTHORIZED))
    )
    ;; Validate authorization (only managers can impose penalties)
    (asserts! (get active authority-data) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get authority-level authority-data) AUTHORITY-MANAGER) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? penalty-records { declaration-id: declaration-id })) ERR-PENALTY-EXISTS)
    
    ;; Create penalty record
    (map-set penalty-records
      { declaration-id: declaration-id }
      {
        penalty-amount: penalty-amount,
        reason: reason,
        imposed-by: tx-sender,
        imposed-timestamp: stacks-block-height,
        paid: false
      }
    )
    
    ;; Update fraud statistics
    (var-set fraud-cases (+ (var-get fraud-cases) u1))
    
    ;; Create audit log
    (create-audit-log
      declaration-id
      "PENALTY_IMPOSED"
      tx-sender
      "Penalty imposed for violation"
    )
    
    (ok true)
  )
)

;; Utility functions
(define-private (is-authorized-authority (authority principal))
  (match (map-get? customs-authorities { authority: authority })
    auth-data (get active auth-data)
    false
  )
)

(define-private (create-audit-log
  (declaration-id (string-ascii 50))
  (action (string-ascii 100))
  (actor principal)
  (details (string-ascii 500))
)
  (let ((log-id (var-get next-log-id)))
    (map-set audit-logs
      { log-id: log-id }
      {
        declaration-id: declaration-id,
        action: action,
        actor: actor,
        timestamp: stacks-block-height,
        details: details
      }
    )
    (var-set next-log-id (+ log-id u1))
    true
  )
)

(define-private (uint-to-string (value uint))
  (if (is-eq value u0)
    "0"
    (if (< value u10)
      "single"
      (if (< value u100)
        "double"
        "triple"
      )
    )
  )
)

;; Read-only functions
(define-read-only (get-declaration (declaration-id (string-ascii 50)))
  (map-get? import-declarations { declaration-id: declaration-id })
)

(define-read-only (get-authority (authority principal))
  (map-get? customs-authorities { authority: authority })
)

(define-read-only (get-payment (payment-id uint))
  (map-get? duty-payments { payment-id: payment-id })
)

(define-read-only (get-audit-log (log-id uint))
  (map-get? audit-logs { log-id: log-id })
)

(define-read-only (get-penalty (declaration-id (string-ascii 50)))
  (map-get? penalty-records { declaration-id: declaration-id })
)

(define-read-only (get-duty-rate (country (string-ascii 50)) (hs-code (string-ascii 20)))
  (map-get? country-duty-rates { country: country, hs-code: hs-code })
)

(define-read-only (get-system-statistics)
  {
    total-declarations: (var-get total-declarations),
    total-duty-collected: (var-get total-duty-collected),
    system-revenue: (var-get system-revenue),
    fraud-cases: (var-get fraud-cases),
    next-payment-id: (var-get next-payment-id),
    next-log-id: (var-get next-log-id)
  }
)

(define-read-only (is-declaration-approved (declaration-id (string-ascii 50)))
  (match (map-get? import-declarations { declaration-id: declaration-id })
    declaration (is-eq (get status declaration) STATUS-APPROVED)
    false
  )
)

(define-read-only (get-importer-declarations (importer principal))
  ;; This would return a list of declaration IDs for the importer
  ;; Implementation simplified for this example
  (some "IMP2024001")
)

;; Admin functions
(define-public (set-duty-rate 
  (country (string-ascii 50))
  (hs-code (string-ascii 20))
  (duty-rate uint)
)
  (begin
    (asserts! (is-authorized-authority tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (<= duty-rate u100) ERR-INVALID-VALUE)
    
    (map-set country-duty-rates
      { country: country, hs-code: hs-code }
      { duty-rate: duty-rate, last-updated: stacks-block-height }
    )
    
    (create-audit-log
      "SYSTEM"
      "DUTY_RATE_UPDATED"
      tx-sender
      "Duty rate updated for country"
    )
    
    (ok true)
  )
)

(define-public (withdraw-system-revenue (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= amount (var-get system-revenue)) ERR-INVALID-VALUE)
    
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (var-set system-revenue (- (var-get system-revenue) amount))
    
    (create-audit-log
      "SYSTEM"
      "REVENUE_WITHDRAWN"
      tx-sender
      "System revenue withdrawn"
    )
    
    (ok amount)
  )
)
