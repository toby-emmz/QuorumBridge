# QuorumBridge

**Version:** 1.0.0

QuorumBridge is a Clarity smart contract that serves as a digital proxy-voting layer for annual general meetings (AGMs) and corporate resolution cycles on the Stacks blockchain. Shareholders can register their voting power, delegate votes to proxies, cast votes on proposals, and verify results transparently and immutably on-chain.

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
- [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Admin and Setup](#admin-and-setup)
  - [Meetings](#meetings)
  - [Proposals](#proposals)
  - [Delegation](#delegation)
  - [Voting](#voting)
  - [Read-Only Functions](#read-only-functions)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [License](#license)

---

## Features

- **Shareholder Registry** -- On-chain registration of shareholders and their respective share counts, maintained by the contract administrator.
- **Meeting Management** -- Create and manage AGMs or special resolution cycles with defined block-height windows.
- **Proposal Lifecycle** -- Create proposals linked to meetings, each with independent voting windows and quorum thresholds.
- **Direct Voting** -- Shareholders cast weighted votes (For, Against, Abstain) proportional to their registered shares.
- **Proxy Delegation** -- Shareholders can delegate their voting power to another principal, who may then cast votes on their behalf.
- **Quorum Enforcement** -- Configurable quorum thresholds in basis points ensure that proposals meet minimum participation requirements before results are considered valid.
- **Transparent Results** -- All vote tallies, quorum status, and pass/fail outcomes are queryable on-chain via read-only functions.

---

## Architecture Overview

QuorumBridge uses the following on-chain data structures:

| Data Structure | Type | Purpose |
|---|---|---|
| `shareholders` | Map: `principal -> uint` | Tracks share balances (voting weight) per shareholder |
| `meetings` | Map: `uint -> tuple` | Stores meeting metadata, block windows, and active status |
| `proposals` | Map: `uint -> tuple` | Stores proposal details, vote tallies, and status |
| `voter-records` | Map: `{voter, proposal-id} -> tuple` | Records individual votes to prevent double-voting |
| `proxy-delegations` | Map: `principal -> principal` | Tracks proxy delegation relationships |
| `meeting-proposals` | Map: `{meeting-id, index} -> uint` | Links proposals to their parent meeting by index |

### Constants

| Constant | Value | Description |
|---|---|---|
| `STATUS_PENDING` | `u0` | Proposal is pending (not yet active) |
| `STATUS_ACTIVE` | `u1` | Proposal is open for voting |
| `STATUS_CLOSED` | `u2` | Proposal has been closed |
| `STATUS_EXECUTED` | `u3` | Proposal has been executed |
| `VOTE_FOR` | `u1` | Vote in favor |
| `VOTE_AGAINST` | `u2` | Vote against |
| `VOTE_ABSTAIN` | `u3` | Abstain from voting |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| `u100` | `ERR_NOT_AUTHORIZED` | Caller is not authorized to perform this action |
| `u101` | `ERR_PROPOSAL_NOT_FOUND` | The specified proposal does not exist |
| `u102` | `ERR_PROPOSAL_NOT_ACTIVE` | The proposal is not in an active state |
| `u103` | `ERR_ALREADY_VOTED` | The voter has already cast a vote on this proposal |
| `u104` | `ERR_NO_VOTING_POWER` | The delegator has zero shares |
| `u105` | `ERR_INVALID_PARAMS` | One or more parameters are invalid |
| `u106` | `ERR_PROPOSAL_EXPIRED` | The proposal voting window has ended |
| `u107` | `ERR_SELF_DELEGATION` | A shareholder cannot delegate to themselves |
| `u108` | `ERR_ALREADY_DELEGATED` | The shareholder has already delegated their vote |
| `u109` | `ERR_QUORUM_NOT_MET` | The quorum threshold has not been reached |
| `u110` | `ERR_NOT_SHAREHOLDER` | The principal is not a registered shareholder |
| `u111` | `ERR_MEETING_NOT_FOUND` | The specified meeting does not exist |
| `u112` | `ERR_MEETING_NOT_ACTIVE` | The meeting is not in an active state |

---

## Contract Functions

### Admin and Setup

These functions are restricted to the contract deployer (`CONTRACT_OWNER`).

#### `register-shareholder`

```
(define-public (register-shareholder (account principal) (shares uint)) -> (response uint uint))
```

Registers a new shareholder or updates an existing shareholder's share balance. Automatically adjusts the total share supply accordingly.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `account` | `principal` | The shareholder's wallet address |
| `shares` | `uint` | Number of shares to assign (must be greater than zero) |

**Returns:** The assigned share count on success.

---

#### `remove-shareholder`

```
(define-public (remove-shareholder (account principal)) -> (response bool uint))
```

Removes a shareholder from the registry, zeroing their shares and clearing any active proxy delegation. Decreases the total share supply.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `account` | `principal` | The shareholder's wallet address |

**Returns:** `true` on success.

---

#### `set-default-quorum-threshold`

```
(define-public (set-default-quorum-threshold (threshold uint)) -> (response uint uint))
```

Updates the contract-wide default quorum threshold, expressed in basis points (1-10000, where 10000 = 100%).

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `threshold` | `uint` | Quorum threshold in basis points (e.g., `5000` for 50%) |

**Returns:** The new threshold value on success.

---

### Meetings

#### `create-meeting`

```
(define-public (create-meeting (title (string-ascii 80)) (start-block uint) (end-block uint)) -> (response uint uint))
```

Creates a new meeting (AGM or special resolution cycle) with a defined block-height window. Admin only.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `title` | `string-ascii 80` | Meeting title |
| `start-block` | `uint` | Block height at which the meeting begins |
| `end-block` | `uint` | Block height at which the meeting ends (must be greater than `start-block`) |

**Returns:** The newly assigned meeting ID.

---

#### `close-meeting`

```
(define-public (close-meeting (meeting-id uint)) -> (response bool uint))
```

Closes an active meeting, preventing new proposals from being added. Admin only.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `meeting-id` | `uint` | The ID of the meeting to close |

**Returns:** `true` on success.

---

### Proposals

#### `create-proposal`

```
(define-public (create-proposal
    (meeting-id uint)
    (title (string-ascii 120))
    (description (string-ascii 256))
    (start-block uint)
    (end-block uint)
    (quorum-threshold uint)
) -> (response uint uint))
```

Creates a new proposal under an active meeting. Each proposal has its own voting window and quorum threshold. Admin only.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `meeting-id` | `uint` | The parent meeting ID |
| `title` | `string-ascii 120` | Proposal title |
| `description` | `string-ascii 256` | Proposal description |
| `start-block` | `uint` | Block height at which voting opens |
| `end-block` | `uint` | Block height at which voting closes |
| `quorum-threshold` | `uint` | Required quorum in basis points (1-10000) |

**Returns:** The newly assigned proposal ID.

---

#### `close-proposal`

```
(define-public (close-proposal (proposal-id uint)) -> (response bool uint))
```

Manually closes an active proposal, ending its voting period. Admin only.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The ID of the proposal to close |

**Returns:** `true` on success.

---

### Delegation

#### `delegate-vote`

```
(define-public (delegate-vote (delegate principal)) -> (response bool uint))
```

Delegates the caller's voting power to another principal. The delegate may then cast proxy votes on the caller's behalf. A shareholder may only have one active delegation at a time and cannot delegate to themselves.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `delegate` | `principal` | The address to receive the delegation |

**Returns:** `true` on success.

---

#### `revoke-delegation`

```
(define-public (revoke-delegation) -> (response bool uint))
```

Revokes the caller's existing proxy delegation. Takes no parameters beyond the caller's identity.

**Returns:** `true` on success.

---

### Voting

#### `cast-vote`

```
(define-public (cast-vote (proposal-id uint) (vote-option uint)) -> (response bool uint))
```

Casts a weighted vote on an active proposal. The vote weight equals the caller's registered share balance. Each shareholder may vote only once per proposal.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The proposal to vote on |
| `vote-option` | `uint` | `u1` (For), `u2` (Against), or `u3` (Abstain) |

**Returns:** `true` on success.

---

#### `cast-proxy-vote`

```
(define-public (cast-proxy-vote (delegator principal) (proposal-id uint) (vote-option uint)) -> (response bool uint))
```

Casts a vote on behalf of a delegator. The caller must be the designated proxy for the given delegator. The vote is recorded under the delegator's address with their share weight.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `delegator` | `principal` | The shareholder who delegated their vote |
| `proposal-id` | `uint` | The proposal to vote on |
| `vote-option` | `uint` | `u1` (For), `u2` (Against), or `u3` (Abstain) |

**Returns:** `true` on success.

---

### Read-Only Functions

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-proposal` | `proposal-id: uint` | `optional tuple` | Returns full proposal details |
| `get-meeting` | `meeting-id: uint` | `optional tuple` | Returns full meeting details |
| `get-voter-record` | `voter: principal, proposal-id: uint` | `optional tuple` | Returns a voter's recorded vote and weight for a proposal |
| `get-shares` | `account: principal` | `uint` | Returns the share balance for a given principal |
| `get-delegation` | `delegator: principal` | `optional principal` | Returns the delegate a shareholder has assigned, if any |
| `get-total-share-supply` | none | `uint` | Returns the total registered share supply |
| `get-default-quorum-threshold` | none | `uint` | Returns the current default quorum threshold in basis points |
| `is-quorum-met` | `proposal-id: uint` | `bool` | Checks whether a proposal has met its quorum requirement |
| `get-proposal-results` | `proposal-id: uint` | `optional tuple` | Returns a summary including vote tallies, quorum status, and pass/fail |
| `get-meeting-proposal` | `meeting-id: uint, index: uint` | `optional uint` | Returns the proposal ID at a given index within a meeting |
| `get-next-proposal-id` | none | `uint` | Returns the next proposal ID to be assigned |
| `get-next-meeting-id` | none | `uint` | Returns the next meeting ID to be assigned |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) (v2.0 or later)
- [Stacks CLI](https://docs.stacks.co/) (for mainnet/testnet deployment)

### Project Setup

1. Install Clarinet if you have not already:

```bash
brew install clarinet
```

Or follow the [Clarinet installation guide](https://github.com/hirosystems/clarinet#installation) for your platform.

2. Create a new Clarinet project:

```bash
clarinet new quorum-bridge
cd quorum-bridge
```

3. Add the contract to your project. Place the contract source in the `contracts/` directory:

```bash
cp quorum-bridge.clar contracts/quorum-bridge.clar
```

4. Register the contract in `Clarinet.toml` if it is not automatically detected:

```toml
[contracts.quorum-bridge]
path = "contracts/quorum-bridge.clar"
clarity_version = 2
epoch = 2.5
```

5. Validate the contract compiles successfully:

```bash
clarinet check
```

---

## Testing

### Interactive Console

Launch the Clarinet console to interact with the contract in a local simulated environment:

```bash
clarinet console
```

Example session:

```clarity
;; Register a shareholder with 1000 shares
(contract-call? .quorum-bridge register-shareholder 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM u1000)

;; Create a meeting
(contract-call? .quorum-bridge create-meeting "2026 Annual General Meeting" u100 u500)

;; Create a proposal under meeting ID 1
(contract-call? .quorum-bridge create-proposal u1 "Board Election" "Vote to elect new board members" u100 u500 u5000)

;; Cast a vote (as the registered shareholder)
(contract-call? .quorum-bridge cast-vote u1 u1)

;; Check results
(contract-call? .quorum-bridge get-proposal-results u1)
```

### Unit Tests

Write unit tests in the `tests/` directory using Clarinet's testing framework with TypeScript (Vitest):

```bash
clarinet test
```

---

## Deployment

### Testnet Deployment

1. Configure your deployment plan in `deployments/default.testnet-plan.yaml` or generate one:

```bash
clarinet deployments generate --testnet
```

2. Ensure your deployer wallet is funded with testnet STX. You can request testnet tokens from the [Stacks Testnet Faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

3. Apply the deployment:

```bash
clarinet deployments apply --testnet
```

### Mainnet Deployment

1. Generate a mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

2. Review the generated plan carefully. Ensure the deployer address and all parameters are correct.

3. Fund the deployer wallet with sufficient STX to cover transaction fees.

4. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

### Post-Deployment

After deploying, the contract deployer address becomes the permanent `CONTRACT_OWNER`. The following steps should be completed:

1. **Register shareholders** -- Call `register-shareholder` for each participant with their correct share allocations.
2. **Set quorum threshold** -- Call `set-default-quorum-threshold` if the default of 50% (5000 basis points) needs adjustment.
3. **Create meetings** -- Call `create-meeting` with appropriate block-height windows for each AGM or resolution cycle.
4. **Create proposals** -- Call `create-proposal` for each agenda item under its parent meeting.
5. **Notify shareholders** -- Distribute proposal IDs and voting windows to shareholders so they may cast votes or delegate proxies before the window closes.

---

## License

This project is provided as-is. See the repository root for license details.