;; title: QuorumBridge
;; version: 1.0.0
;; summary: Digital proxy-voting layer for AGMs and corporate resolution cycles
;; description: QuorumBridge enables on-chain proxy voting for annual general
;;   meetings and corporate resolutions. Shareholders can delegate voting power,
;;   cast votes on proposals, and verify results transparently.

;; ============================================================================
;; Constants
;; ============================================================================

;; Contract deployer is the admin
(define-constant CONTRACT_OWNER tx-sender)

;; Error codes
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u101))
(define-constant ERR_PROPOSAL_NOT_ACTIVE (err u102))
(define-constant ERR_ALREADY_VOTED (err u103))
(define-constant ERR_NO_VOTING_POWER (err u104))
(define-constant ERR_INVALID_PARAMS (err u105))
(define-constant ERR_PROPOSAL_EXPIRED (err u106))
(define-constant ERR_SELF_DELEGATION (err u107))
(define-constant ERR_ALREADY_DELEGATED (err u108))
(define-constant ERR_QUORUM_NOT_MET (err u109))
(define-constant ERR_NOT_SHAREHOLDER (err u110))
(define-constant ERR_MEETING_NOT_FOUND (err u111))
(define-constant ERR_MEETING_NOT_ACTIVE (err u112))

;; Proposal status
(define-constant STATUS_PENDING u0)
(define-constant STATUS_ACTIVE u1)
(define-constant STATUS_CLOSED u2)
(define-constant STATUS_EXECUTED u3)

;; Vote options
(define-constant VOTE_FOR u1)
(define-constant VOTE_AGAINST u2)
(define-constant VOTE_ABSTAIN u3)

;; ============================================================================
;; Data Variables
;; ============================================================================

;; Auto-incrementing IDs
(define-data-var next-proposal-id uint u1)
(define-data-var next-meeting-id uint u1)

;; Total registered share supply for quorum calculations
(define-data-var total-share-supply uint u0)

;; Default quorum threshold in basis points (e.g. 5000 = 50%)
(define-data-var default-quorum-threshold uint u5000)

;; ============================================================================
;; Data Maps
;; ============================================================================

;; Shareholder registry: maps principal -> share count (voting power)
(define-map shareholders principal uint)

;; Meeting registry
(define-map meetings uint {
    title: (string-ascii 80),
    created-by: principal,
    start-block: uint,
    end-block: uint,
    is-active: bool,
    proposal-count: uint
})

;; Proposal details
(define-map proposals uint {
    meeting-id: uint,
    title: (string-ascii 120),
    description: (string-ascii 256),
    proposer: principal,
    status: uint,
    start-block: uint,
    end-block: uint,
    votes-for: uint,
    votes-against: uint,
    votes-abstain: uint,
    total-votes-cast: uint,
    quorum-threshold: uint
})

;; Tracks whether a voter has voted on a specific proposal
;; Key: { voter, proposal-id }
(define-map voter-records { voter: principal, proposal-id: uint } {
    vote-option: uint,
    weight: uint
})

;; Proxy delegation: delegator -> delegate
(define-map proxy-delegations principal principal)

;; Meeting-to-proposals listing (meeting-id, index) -> proposal-id
(define-map meeting-proposals { meeting-id: uint, index: uint } uint)

;; ============================================================================
;; Private Functions
;; ============================================================================

;; Check if caller is contract owner
(define-private (is-contract-owner)
    (is-eq tx-sender CONTRACT_OWNER)
)

;; Get effective voting power (own shares + any delegated shares are handled at vote time)
(define-private (get-share-balance (account principal))
    (default-to u0 (map-get? shareholders account))
)

;; Check if a proposal is currently in its voting window
(define-private (is-in-voting-window (prop-id uint))
    (match (map-get? proposals prop-id)
        proposal (and
            (>= stacks-block-height (get start-block proposal))
            (<= stacks-block-height (get end-block proposal))
            (is-eq (get status proposal) STATUS_ACTIVE)
        )
        false
    )
)

;; ============================================================================
;; Public Functions - Admin / Setup
;; ============================================================================

;; Register a shareholder with a given number of shares
(define-public (register-shareholder (account principal) (shares uint))
    (begin
        (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
        (asserts! (> shares u0) ERR_INVALID_PARAMS)
        (let ((current-shares (get-share-balance account)))
            ;; Update total supply: remove old, add new
            (var-set total-share-supply
                (+ (- (var-get total-share-supply) current-shares) shares)
            )
            (map-set shareholders account shares)
            (ok shares)
        )
    )
)

;; Remove a shareholder
(define-public (remove-shareholder (account principal))
    (begin
        (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
        (let ((current-shares (get-share-balance account)))
            (asserts! (> current-shares u0) ERR_NOT_SHAREHOLDER)
            (var-set total-share-supply
                (- (var-get total-share-supply) current-shares)
            )
            (map-delete shareholders account)
            (map-delete proxy-delegations account)
            (ok true)
        )
    )
)

;; Update default quorum threshold (in basis points, max 10000)
(define-public (set-default-quorum-threshold (threshold uint))
    (begin
        (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
        (asserts! (and (> threshold u0) (<= threshold u10000)) ERR_INVALID_PARAMS)
        (var-set default-quorum-threshold threshold)
        (ok threshold)
    )
)

;; ============================================================================
;; Public Functions - Meetings
;; ============================================================================

;; Create a new meeting (AGM or special resolution cycle)
(define-public (create-meeting
    (title (string-ascii 80))
    (start-block uint)
    (end-block uint)
)
    (begin
        (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
        (asserts! (> end-block start-block) ERR_INVALID_PARAMS)
        (let ((meeting-id (var-get next-meeting-id)))
            (map-set meetings meeting-id {
                title: title,
                created-by: tx-sender,
                start-block: start-block,
                end-block: end-block,
                is-active: true,
                proposal-count: u0
            })
            (var-set next-meeting-id (+ meeting-id u1))
            (ok meeting-id)
        )
    )
)

;; Close a meeting (admin only)
(define-public (close-meeting (meeting-id uint))
    (begin
        (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
        (match (map-get? meetings meeting-id)
            meeting (begin
                (map-set meetings meeting-id
                    (merge meeting { is-active: false })
                )
                (ok true)
            )
            ERR_MEETING_NOT_FOUND
        )
    )
)

;; ============================================================================
;; Public Functions - Proposals
;; ============================================================================

;; Create a proposal under a meeting
(define-public (create-proposal
    (meeting-id uint)
    (title (string-ascii 120))
    (description (string-ascii 256))
    (start-block uint)
    (end-block uint)
    (quorum-threshold uint)
)
    (begin
        (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
        (asserts! (> end-block start-block) ERR_INVALID_PARAMS)
        (asserts! (and (> quorum-threshold u0) (<= quorum-threshold u10000)) ERR_INVALID_PARAMS)
        (match (map-get? meetings meeting-id)
            meeting (begin
                (asserts! (get is-active meeting) ERR_MEETING_NOT_ACTIVE)
                (let (
                    (prop-id (var-get next-proposal-id))
                    (prop-index (get proposal-count meeting))
                )
                    (map-set proposals prop-id {
                        meeting-id: meeting-id,
                        title: title,
                        description: description,
                        proposer: tx-sender,
                        status: STATUS_ACTIVE,
                        start-block: start-block,
                        end-block: end-block,
                        votes-for: u0,
                        votes-against: u0,
                        votes-abstain: u0,
                        total-votes-cast: u0,
                        quorum-threshold: quorum-threshold
                    })
                    ;; Link proposal to meeting
                    (map-set meeting-proposals
                        { meeting-id: meeting-id, index: prop-index }
                        prop-id
                    )
                    ;; Update meeting proposal count
                    (map-set meetings meeting-id
                        (merge meeting { proposal-count: (+ prop-index u1) })
                    )
                    (var-set next-proposal-id (+ prop-id u1))
                    (ok prop-id)
                )
            )
            ERR_MEETING_NOT_FOUND
        )
    )
)

;; Close a proposal manually (admin)
(define-public (close-proposal (proposal-id uint))
    (begin
        (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
        (match (map-get? proposals proposal-id)
            proposal (begin
                (asserts! (is-eq (get status proposal) STATUS_ACTIVE) ERR_PROPOSAL_NOT_ACTIVE)
                (map-set proposals proposal-id
                    (merge proposal { status: STATUS_CLOSED })
                )
                (ok true)
            )
            ERR_PROPOSAL_NOT_FOUND
        )
    )
)

;; ============================================================================
;; Public Functions - Delegation
;; ============================================================================

;; Delegate your voting power to another shareholder (proxy)
(define-public (delegate-vote (delegate principal))
    (begin
        (asserts! (not (is-eq tx-sender delegate)) ERR_SELF_DELEGATION)
        (asserts! (> (get-share-balance tx-sender) u0) ERR_NOT_SHAREHOLDER)
        (asserts! (is-none (map-get? proxy-delegations tx-sender)) ERR_ALREADY_DELEGATED)
        (map-set proxy-delegations tx-sender delegate)
        (ok true)
    )
)

;; Revoke proxy delegation
(define-public (revoke-delegation)
    (begin
        (asserts! (is-some (map-get? proxy-delegations tx-sender)) ERR_INVALID_PARAMS)
        (map-delete proxy-delegations tx-sender)
        (ok true)
    )
)

;; ============================================================================
;; Public Functions - Voting
;; ============================================================================

;; Cast a vote on a proposal
(define-public (cast-vote (proposal-id uint) (vote-option uint))
    (begin
        ;; Validate vote option
        (asserts! (or
            (is-eq vote-option VOTE_FOR)
            (is-eq vote-option VOTE_AGAINST)
            (is-eq vote-option VOTE_ABSTAIN)
        ) ERR_INVALID_PARAMS)
        ;; Voter must be a shareholder
        (let ((voter-shares (get-share-balance tx-sender)))
            (asserts! (> voter-shares u0) ERR_NOT_SHAREHOLDER)
            (match (map-get? proposals proposal-id)
                proposal (begin
                    ;; Proposal must be active
                    (asserts! (is-eq (get status proposal) STATUS_ACTIVE) ERR_PROPOSAL_NOT_ACTIVE)
                    ;; Must be within voting window
                    (asserts! (>= stacks-block-height (get start-block proposal)) ERR_PROPOSAL_NOT_ACTIVE)
                    (asserts! (<= stacks-block-height (get end-block proposal)) ERR_PROPOSAL_EXPIRED)
                    ;; Must not have already voted
                    (asserts! (is-none (map-get? voter-records
                        { voter: tx-sender, proposal-id: proposal-id }
                    )) ERR_ALREADY_VOTED)
                    ;; Record the vote
                    (map-set voter-records
                        { voter: tx-sender, proposal-id: proposal-id }
                        { vote-option: vote-option, weight: voter-shares }
                    )
                    ;; Update proposal tallies
                    (map-set proposals proposal-id
                        (merge proposal {
                            votes-for: (if (is-eq vote-option VOTE_FOR)
                                (+ (get votes-for proposal) voter-shares)
                                (get votes-for proposal)
                            ),
                            votes-against: (if (is-eq vote-option VOTE_AGAINST)
                                (+ (get votes-against proposal) voter-shares)
                                (get votes-against proposal)
                            ),
                            votes-abstain: (if (is-eq vote-option VOTE_ABSTAIN)
                                (+ (get votes-abstain proposal) voter-shares)
                                (get votes-abstain proposal)
                            ),
                            total-votes-cast: (+ (get total-votes-cast proposal) voter-shares)
                        })
                    )
                    (ok true)
                )
                ERR_PROPOSAL_NOT_FOUND
            )
        )
    )
)

;; Cast a vote on behalf of a delegator (proxy voting)
(define-public (cast-proxy-vote
    (delegator principal)
    (proposal-id uint)
    (vote-option uint)
)
    (begin
        ;; Validate vote option
        (asserts! (or
            (is-eq vote-option VOTE_FOR)
            (is-eq vote-option VOTE_AGAINST)
            (is-eq vote-option VOTE_ABSTAIN)
        ) ERR_INVALID_PARAMS)
        ;; Caller must be the designated proxy for delegator
        (match (map-get? proxy-delegations delegator)
            delegate (begin
                (asserts! (is-eq tx-sender delegate) ERR_NOT_AUTHORIZED)
                (let ((delegator-shares (get-share-balance delegator)))
                    (asserts! (> delegator-shares u0) ERR_NO_VOTING_POWER)
                    (match (map-get? proposals proposal-id)
                        proposal (begin
                            (asserts! (is-eq (get status proposal) STATUS_ACTIVE) ERR_PROPOSAL_NOT_ACTIVE)
                            (asserts! (>= stacks-block-height (get start-block proposal)) ERR_PROPOSAL_NOT_ACTIVE)
                            (asserts! (<= stacks-block-height (get end-block proposal)) ERR_PROPOSAL_EXPIRED)
                            ;; Delegator must not have already voted
                            (asserts! (is-none (map-get? voter-records
                                { voter: delegator, proposal-id: proposal-id }
                            )) ERR_ALREADY_VOTED)
                            ;; Record vote under the delegator
                            (map-set voter-records
                                { voter: delegator, proposal-id: proposal-id }
                                { vote-option: vote-option, weight: delegator-shares }
                            )
                            ;; Update proposal tallies
                            (map-set proposals proposal-id
                                (merge proposal {
                                    votes-for: (if (is-eq vote-option VOTE_FOR)
                                        (+ (get votes-for proposal) delegator-shares)
                                        (get votes-for proposal)
                                    ),
                                    votes-against: (if (is-eq vote-option VOTE_AGAINST)
                                        (+ (get votes-against proposal) delegator-shares)
                                        (get votes-against proposal)
                                    ),
                                    votes-abstain: (if (is-eq vote-option VOTE_ABSTAIN)
                                        (+ (get votes-abstain proposal) delegator-shares)
                                        (get votes-abstain proposal)
                                    ),
                                    total-votes-cast: (+ (get total-votes-cast proposal) delegator-shares)
                                })
                            )
                            (ok true)
                        )
                        ERR_PROPOSAL_NOT_FOUND
                    )
                )
            )
            ERR_NOT_AUTHORIZED
        )
    )
)

;; ============================================================================
;; Read-Only Functions
;; ============================================================================

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
    (map-get? proposals proposal-id)
)

;; Get meeting details
(define-read-only (get-meeting (meeting-id uint))
    (map-get? meetings meeting-id)
)

;; Get a voter's record on a specific proposal
(define-read-only (get-voter-record (voter principal) (proposal-id uint))
    (map-get? voter-records { voter: voter, proposal-id: proposal-id })
)

;; Get shareholder share balance
(define-read-only (get-shares (account principal))
    (get-share-balance account)
)

;; Get who a shareholder has delegated to
(define-read-only (get-delegation (delegator principal))
    (map-get? proxy-delegations delegator)
)

;; Get total registered share supply
(define-read-only (get-total-share-supply)
    (var-get total-share-supply)
)

;; Get current default quorum threshold
(define-read-only (get-default-quorum-threshold)
    (var-get default-quorum-threshold)
)

;; Check if quorum was met for a proposal
(define-read-only (is-quorum-met (proposal-id uint))
    (match (map-get? proposals proposal-id)
        proposal (let (
            (supply (var-get total-share-supply))
            (votes-cast (get total-votes-cast proposal))
            (threshold (get quorum-threshold proposal))
        )
            (if (is-eq supply u0)
                false
                ;; votes-cast * 10000 >= threshold * supply
                (>= (* votes-cast u10000) (* threshold supply))
            )
        )
        false
    )
)

;; Get proposal results summary
(define-read-only (get-proposal-results (proposal-id uint))
    (match (map-get? proposals proposal-id)
        proposal (some {
            votes-for: (get votes-for proposal),
            votes-against: (get votes-against proposal),
            votes-abstain: (get votes-abstain proposal),
            total-votes-cast: (get total-votes-cast proposal),
            quorum-met: (>= (* (get total-votes-cast proposal) u10000)
                           (* (get quorum-threshold proposal) (var-get total-share-supply))),
            passed: (and
                (> (get votes-for proposal) (get votes-against proposal))
                (>= (* (get total-votes-cast proposal) u10000)
                     (* (get quorum-threshold proposal) (var-get total-share-supply)))
            )
        })
        none
    )
)

;; Get the proposal ID at a given index within a meeting
(define-read-only (get-meeting-proposal (meeting-id uint) (index uint))
    (map-get? meeting-proposals { meeting-id: meeting-id, index: index })
)

;; Get next proposal ID (useful for front-ends)
(define-read-only (get-next-proposal-id)
    (var-get next-proposal-id)
)

;; Get next meeting ID
(define-read-only (get-next-meeting-id)
    (var-get next-meeting-id)
)
