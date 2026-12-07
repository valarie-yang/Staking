# Fixed-Term Staking Rewards

A single-campaign ERC-20 staking protocol with time-locked principal, tier-weighted rewards, and a pre-funded annual reward budget.

**Status:** V1.1 protocol specification, revised 2026-12-06; contract implementation and verification are pending.

**Scope:** ERC-20 custody, time-dependent reward accounting and explicitly defined acceptance invariants. No contract build, test execution or deployment result is claimed.

## Overview

Participants deposit STK during a seven-day enrollment window and select a fixed lock tier. All positions begin accruing RWD at the same reward start timestamp. Rewards accrue at each participant’s fixed share of the enrollment weight over time; users may claim rewards independently of withdrawing principal. Once their selected lock matures, users may withdraw all principal even before the campaign ends; earned but unclaimed rewards remain claimable, and no further rewards accrue after withdrawal.

The protocol separates principal custody from reward funding. Each pool runs one immutable campaign, with no renewal or additional funding.

## Protocol Parameters

| Parameter | Value |
|---|---|
| Staking asset | STK (18 decimals) |
| Reward asset | RWD (18 decimals) |
| Test token supply | 1,000,000 of each, minted once |
| Enrollment delay after funding | 1 hour |
| Enrollment duration | 7 days |
| Reward duration | 365 days (31,536,000 seconds) |
| Example budget | 63,072 RWD |
| Example emission rate | 0.002 RWD/sec |
| Minimum deposit | 1 STK |
| Basis-point denominator | 10,000 |
| Reward denominator | Fixed total enrollment weight |

| Tier ID (uint8) | Lock duration | Multiplier | Basis points | Display weight for 100 STK |
|---:|---:|---:|---:|---:|
| 0 | 30 days | 1.1× | 11,000 | 110 |
| 1 | 90 days | 1.3× | 13,000 | 130 |
| 2 | 180 days | 1.5× | 15,000 | 150 |
| 3 | 365 days | 2.0× | 20,000 | 200 |

## Architecture

```mermaid
flowchart LR
    Admin -->|RWD funding| Pool[StakingRewards]
    Alice[Participant] -->|STK deposit| Pool
    Pool -->|RWD claim| Alice
    Pool -->|STK at maturity| Alice
    Pool --- Ledger[Enrollment weights and user positions]
```

- **STK:** independent fixed-supply staking asset.
- **RWD:** independent fixed-supply reward asset.
- **StakingRewards:** non-upgradeable custody and reward accounting contract.
- **Foundry / Anvil:** intended local development and verification environment.

## Function-to-Module Map

**Test asset fixture**

- **Contract responsibilities：** In StakingRewards.t.sol, define a test-only FixedSupplyToken(string name_, string symbol_, address recipient) and deploy it twice; recipient must be nonzero; mint 10²⁴ smallest units once, no further mint authority
- **Verification：** Supply, decimals, transfers, allowances

**Configuration and funding**

- **Contract responsibilities：** Constructor, start, status; schedule one campaign and verify RWD received
- **Verification：** Invalid configuration, budget bounds, lifecycle

**Position registration**

- **Contract responsibilities：** stake; validate tier and enrollment, persist principal, weight and maturity
- **Verification：** Four tiers, exact receipt, one position per address

**Reward accounting**

- **Contract responsibilities：** earned = cumulative fixed-share entitlement minus claimed rewards
- **Verification：** Time cap, fixed denominator, withdrawal freeze, exact rounding

**Reward payout**

- **Contract responsibilities：** claim; compute cumulative entitlement minus claimed, increase user claimed and totalPaid before paying RWD
- **Verification：** Independent claims, zero-reward errors, conservation

**Principal payout**

- **Contract responsibilities：** withdraw; freeze cumulative entitlement using old weight, clear principal and active weight, reduce corresponding pool totals, preserve enrollmentWeight, return STK
- **Verification：** Maturity, retained accrued rewards, no further accrual

**Administration**

- **Contract responsibilities：** pause, unpause, getters and events
- **Verification：** Fixed admin, error precedence, withdrawals and claims while paused


Use a fixed administrator and an independent pause flag; do not expose ownership transfer, arbitrary rescue or a generic pause mechanism that changes the specified validation order. The pool never mints tokens. Implement and verify the modules in dependency order: fixed-supply tokens, funding and lifecycle, stake registration, direct reward calculation, claim and withdrawal, then administration and observability. Fault-injection tokens are test-only substitutes, not supported deployment assets.

## Campaign Lifecycle

| Status | Condition |
|---|---|
| 0 — Unfunded | Campaign not funded |
| 1 — Scheduled | Funded; before enrollmentStart |
| 2 — EnrollmentOpen | enrollmentStart ≤ time < rewardStart |
| 3 — RewardsActive | rewardStart ≤ time < rewardEnd |
| 4 — Ended | time ≥ rewardEnd |

Funding at timestamp T schedules enrollment for T + 1 hour. The enrollment window lasts seven days, ending exactly at rewardStart. The reward window ends at rewardStart + 365 days. All lock maturities are calculated from rewardStart.

Relative to enrollment opening, reward accrual starts on day 7 and the four tiers unlock on days 37, 97, 187 and 372. Deposits are already in custody during enrollment but earn no rewards and cannot be withdrawn. Total custody before maturity may therefore exceed the selected lock duration by up to seven days.

The pause flag is independent of campaign status. It blocks new stakes only and retains its last value after rewardStart. Time windows use fixed seconds, not calendar years.

## Functional Requirements

### 1. Initialization and Funding

- Configure distinct, nonzero contract addresses for STK and RWD and a fixed nonzero administrator. Validate token code, readable metadata, 18 decimals and the specified fixed initial supply (10²⁴ smallest units each); deploy only known fixed-supply exact-transfer test tokens.
- Only the administrator may call `start(budgetWei)`, once per pool.
- The budget must be positive, at most 1,000,000 RWD, and divisible by 31,536,000 in smallest units. The minimum valid budget is 31,536,000 wei RWD; the maximum is floor(10²⁴ / 31,536,000) × 31,536,000 = 999,999,999,999,999,984,096,000 wei. The nominal 1,000,000 RWD cap itself is not divisible and is invalid. A failed start leaves the campaign unfunded and may be retried.
- Verify that the RWD received equals the requested budget. Pre-existing token balances are not funding.
- Persist the funded budget, timestamps and emission rate. No subsequent modification is permitted.

### 2. Staking

- Accept deposits only during enrollment and while unpaused.
- Enforce the minimum amount and the four valid tier IDs.
- Each address may successfully stake only once, including after withdrawal.
- Register the actual principal received, selected multiplier, active weight and maturity; accumulate enrollmentWeight separately from active totalWeight.
- Verify exact receipt of STK. No top-ups, partial withdrawals, or early withdrawals (withdrawals before lock maturity).

### 3. Rewards and Claims

- Accrue rewards only inside the reward window and while the participant has not withdrawn.
- Use each participant’s enrollment weight divided by the total enrollment weight, fixed at the enrollment cutoff. Withdrawing does not redistribute future unearned rewards.
- Keep earned rewards separate from principal and allow independent claims.
- Reject claims with no available rewards. A claim at the same timestamp does not create new rewards.
- Stop accrual at rewardEnd; previously earned rewards remain claimable.

### 4. Withdrawal

- Require an existing position and a timestamp at or after its lock maturity, regardless of whether the reward campaign has ended. Before maturity, revert with StillLocked().
- Freeze the user’s cumulative entitlement, then remove their principal and active weight; enrollmentWeight remains unchanged.
- Return the full STK principal; settle rewards through the earlier of withdrawal time and rewardEnd, preserve unpaid earned rewards for separate claims, and stop accruing new rewards for the withdrawn position. No earned rewards are forfeited.
- Preserve the historical tier, maturity and permanent participation marker.
- An expired position retains its original recorded weight until withdrawal. At rewardEnd emissions stop; principal and recorded weights stay intact until withdrawal. Withdrawals do not claim rewards automatically or call RWD; claims do not call STK. A failure transferring one asset must not prevent an otherwise valid operation involving only the other.

### 5. Administration

- The administrator participates under the same rules as other users; both EOAs and contracts may stake. Only the fixed administrator may pause or resume enrollment after funding and before rewardStart.
- Repeated pause or resume in the wrong state must revert.
- Pause must not prevent claims or mature withdrawals.
- No administrator-controlled asset withdrawal, upgrade, ownership transfer, campaign renewal or parameter update.

### Withdrawal and Reward Entitlement

The examples below use the first lock tier of 30 days, measured from the start of the reward period.

| Withdrawal time | Principal | Reward entitlement |
|---|---|---|
| 1 second before the 30-day lock expires | Reverts: lock has not matured | Earned rewards remain independently claimable |
| At the 30-day lock expiry | Full STK returned | Earned rewards through withdrawal remain claimable |
| Day 180 (if still staked) | Full STK returned | Includes eligible rewards earned after lock maturity |
| Day 365 or later | Full STK returned | Accrual capped at rewardEnd; unpaid earned rewards remain claimable |
| After withdrawal | Principal and recorded weight are zero | No new accrual; previously earned unpaid rewards remain claimable |

If all users select the 30-day tier and withdraw at maturity, the pool stops allocating new rewards for the remaining 335 days because no active position remains; totalWeight is zero while enrollmentWeight stays fixed. At the example rate, the first 30 days have a theoretical emission of 5,184 RWD (subject to rounding); the remaining 57,888 RWD is unallocated. Outstanding earned rewards remain reserved for their owners and can be claimed independently after withdrawal.

## Reward Model

All participants register before the reward window. The contract tracks both outstanding stake weight and the cumulative enrollment weight, which is fixed automatically when enrollment closes. No new position may enter during rewards and withdrawal changes only outstanding weight.

```text
weight = principalWei × multiplierBps
rewardRate = fundedBudget / 31,536,000
elapsed = max(0, min(now, rewardEnd) − rewardStart)
emission = elapsed × rewardRate
cumulativeEntitlement (active) = floor(emission × weight / enrollmentWeight)
earned = cumulativeEntitlement − previouslyClaimed
```

No accrual before rewardStart, for unregistered users or for a zero enrollment denominator. On withdrawal freeze cumulative entitlement at the earlier of withdrawal and rewardEnd, then remove principal and outstanding weight. Claim pays only the unpaid difference. Use Math.mulDiv for a single downward rounding of cumulative entitlement. Repeated claims at the same timestamp cannot increase total entitlement, and claim frequency cannot change cumulative allocation. No user enumeration, periodic bookkeeping, global reward index or personal index checkpoints are necessary. Unused allocations are not redistributed.

### Worked Example

Alice and Bob each deposit 100 STK during enrollment. Alice chooses 30 days (110 display weight), Bob chooses 365 days (200 display weight). For the first 15,500 seconds of the reward period:

| | Alice | Bob |
|---|---:|---:|
| Principal | 100 STK | 100 STK |
| Display weight | 110 | 200 |
| Share of the 31 RWD emission | 11 RWD | 20 RWD |

After Alice withdraws at maturity, Bob continues accruing at 200/310 of the emissions; Alice’s future unearned portion stays in the pool. Alice may still claim any unpaid rewards. Multipliers determine relative allocation, not a guaranteed APY.

## Required Public Interface

```solidity
interface IStakingRewards {
    function start(uint256 budgetWei) external;
    function stake(uint256 amount, uint8 tier) external;
    function claim() external;
    function withdraw() external;
    function pause() external;
    function unpause() external;

    function status() external view returns (uint8);
    function paused() external view returns (bool);
    function hasStaked(address user) external view returns (bool);
    function totalPrincipal() external view returns (uint256);
    function totalWeight() external view returns (uint256);
    function enrollmentWeight() external view returns (uint256);
    function principalOf(address user) external view returns (uint256);
    function weightOf(address user) external view returns (uint256);
    function multiplierBpsOf(address user) external view returns (uint256);
    function unlockTimeOf(address user) external view returns (uint256);
    function earned(address user) external view returns (uint256);
    function fundedBudget() external view returns (uint256);
    function totalPaid() external view returns (uint256);
    function rewardRate() external view returns (uint256);
    function enrollmentStart() external view returns (uint256);
    function rewardStart() external view returns (uint256);
    function rewardEnd() external view returns (uint256);
    function stakingToken() external view returns (address);
    function rewardToken() external view returns (address);
    function admin() external view returns (address);
}
```

Constructor: `StakingRewards(address stk, address rwd, address admin)`.

Amounts are denominated in smallest token units; exposed weight = principalWei × multiplierBps (not divided by 10,000), and display weight = internal weight / 10²². Withdrawn.weight is the removed active weight. Unregistered positions return zero values. All campaign timestamps, funding, rates and accounting values start at zero; paused and hasStaked start false. Read-only queries do not mutate state. Historical maturity and multiplier remain readable after withdrawal.

## Required Events

```solidity
event CampaignScheduled(
    address indexed admin,
    uint256 budget,
    uint256 enrollmentStart,
    uint256 rewardStart,
    uint256 rewardEnd,
    uint256 rewardRate
);
event Staked(
    address indexed user,
    uint256 amount,
    uint8 tier,
    uint256 weight,
    uint256 unlockTime
);
event Withdrawn(address indexed user, uint256 amount, uint256 weight);
event RewardClaimed(address indexed user, uint256 amount);
event Paused(address indexed admin);
event Unpaused(address indexed admin);
```

## Required Errors

**Constructor**

- InvalidConfiguration()

**start**

1. Unauthorized()
2. AlreadyFunded()
3. InvalidBudget()
4. ReceiptMismatch()

**stake**

1. NotFunded()
2. AlreadyStaked()
3. EnrollmentNotStarted()
4. EnrollmentClosed()
5. StakingPaused()
6. InvalidAmount()
7. InvalidTier()
8. ReceiptMismatch()

**claim**

1. NotFunded()
2. NoReward()

**withdraw**

1. NoPosition()
2. StillLocked()

**pause**

1. Unauthorized()
2. NotFunded()
3. EnrollmentClosed()
4. AlreadyPaused()

**unpause**

1. Unauthorized()
2. NotFunded()
3. EnrollmentClosed()
4. NotPaused()


Token transfer failures propagate through the token/SafeERC20. ReceiptMismatch is for exact funding/staking receipts; claim/withdraw do not require caller allowances. The supported assets transfer exact amounts. Successful business operations emit the corresponding event exactly once, with Withdrawn.weight the removed active weight; withdrawal does not emit RewardClaimed. Failed operations leave balances, events and accounting unchanged. All six state-changing entry points share a reentrancy guard; guard failures precede business validation. Unauthorized administration and duplicate participation take precedence as listed; withdrawals and claims pay only the caller.

## Implementation Constraints

- Solidity ^0.8.28; OpenZeppelin Contracts v5.1.0.
- Use IERC20, IERC20Metadata, SafeERC20, ReentrancyGuard and Math.mulDiv. Invalid or unreadable token metadata must map to InvalidConfiguration, including malformed return data; validate using the declared token assumptions. Preserve address and uint8 getter ABI even if internal variables use token interfaces or enums.
- Validate permissions and conditions before committing economic changes; maintain consistent accounting around external transfers.
- No participant enumeration in production accounting.
- No minting authority for the staking pool, extra reward periods, NFT bonuses, compounding, or upgrade mechanisms.

## Testing Requirements

**Funding**

- Valid budget, timestamp setup, exact receipt, duplicate funding, invalid budgets and unauthorized calls

**Enrollment**

- Opening and closing boundaries, all four tiers, minimum amount, invalid tier, repeated deposits

**Rewards**

- Zero accrual during enrollment, identical accrual regardless of enrollment time, fixed enrollment-weight allocations, no redistribution after withdrawal, end-of-period cutoff

**Withdrawal**

- Each tier's maturity boundary, full principal return, retained historical rewards, permanent participation restriction

**Administration**

- Pause/resume rules, correct errors, claims and mature withdrawal remain available

**Observability**

- All public getters, five lifecycle states, pause flag and six complete events

**Accounting**

- Principal and weight equality, reward solvency, precision and balance conservation


Invariants over all test participants:

```text
totalPrincipal = sum(principalOf(user))
totalWeight = sum(weightOf(user))
enrollmentWeight = sum(original registered weights)
STK balance held by pool >= totalPrincipal
totalPaid + sum(earned(user)) <= fundedBudget
RWD balance held by pool >= fundedBudget - totalPaid
```

For each registered user, cumulative paid plus pending must equal the independently calculated cumulative entitlement rounded down to wei. Relative to the sum of theoretical eligible entitlements (not the entire budget), aggregate rounding loss is less than N wei for N>0 participants and zero when N=0. If exactly one address enrolls and holds through all 365 days, it must receive the entire budget exactly. The enrollment denominator cannot change after enrollment, even on withdrawal.

### Boundary Cases

- Verify minimum and maximum divisible budgets and adjacent invalid values; minimum stake minus/at/plus one wei.
- Check all five lifecycle states against every operation, including compound-error priority and pauses that persist beyond enrollment.
- No participants (including enrollment paused throughout), all users withdrawing after their respective lock maturities but before rewardEnd, and unwithdrawn principal at rewardEnd. For the all-30-day case, verify full principal return, totalPrincipal, totalWeight and all principalOf/weightOf become zero, enrollmentWeight remains unchanged, totalPaid is unchanged by withdrawal, earned is preserved and frozen until claimed, and subsequent claims pay that exact stored entitlement. Unallocated budget remains in the pool.
- At rewardStart−1, rewardStart, rewardStart+1 and rewardEnd−1, rewardEnd, rewardEnd+1, verify time and reward behavior.
- Check claim/withdraw and two mature withdrawals in either order at the same timestamp using an exact scenario (same final balances, accounting and event parameters, not necessarily event order); pause/stake ordering, independent asset failure, and no reward for unregistered users. Verify that when exactly one address enrolls and holds for all 365 days, it receives the entire budget exactly.
- Compare claim frequencies: cumulative paid plus pending at the same timestamp must match exactly. Verify minimum emissions (one user earns 1 wei after one second; three equal users earn 1 wei each after three seconds); check maximum supply/weight, invalid token configurations and direct token transfers.
- [Product design (中文)](staking产品设计.md) covers user-facing rules. Detailed technical acceptance follows.

### Detailed acceptance cases

**Lifecycle and permissions**

- Unfunded: valid admin start only; stake/claim and pause/unpause NotFunded; withdraw NoPosition.
- Scheduled: repeat start AlreadyFunded; stake EnrollmentNotStarted; claim NoReward; withdraw NoPosition; pause/unpause according to flag.
- EnrollmentOpen: eligible new stake succeeds only if unpaused; claim NoReward; withdrawal StillLocked with position or NoPosition without; pause/unpause according to flag.
- RewardsActive: new stake EnrollmentClosed; claim if accrued unpaid; mature withdrawal permitted; pause/unpause EnrollmentClosed.
- Ended: claim historical unpaid rewards; withdraw any existing principal; no stake, renewal or admin pause changes. AlreadyFunded for repeat start in every funded state. AlreadyStaked has priority over time or pause for a previously enrolled address. Unauthorized administration takes priority.

**Funding, inputs and time**

- Valid minimum 31,536,000 wei and maximum 999,999,999,999,999,984,096,000 wei. Reject 0, min−1, min+1, max+1, max+31,536,000, 10²⁴ and 10²⁴+1. Verify fundedBudget and precise rewardRate, maximum valid rate 31,709,791,983,764,586 wei/s.
- Test 1 STK−1 (reject), 1 STK, +1 wei in separate addresses. Exercise uint8 tiers 0–3 and reject 4/255. Verify original internal weight and all four maturity times; before maturity by one second StillLocked, at maturity succeeds.
- Check enrollmentStart−1, enrollmentStart, rewardStart−1 and rewardStart. No accrual before or at rewardStart, first accrual at +1. Last-second 365-day registrant unlocks at rewardEnd; compare earned at end and end+1 with no write.

**Reward and failure cases**

- A=30 days, B=365 days, each 100 STK, enroll first/last seconds. At +15,500s exactly 11/20 RWD. A withdrawal freezes A and B continues 200/310 share; no redistribution. All users withdraw at 30 days: totalPrincipal and totalWeight become zero, enrollmentWeight fixed, totalPaid unchanged, historical earned frozen through campaign end; later claims exact. Zero registered users: zero weight and earned, full funding remains.
- Minimum emissions with 3 equal users: +1s earns 0 each, NoReward; +3s earns 1 wei each, immediate repeat NoReward. Sole registrant +1s earns 1 wei. Normal budget 3 equal users +1s: 666,666,666,666,666 wei per user. Compare different claim frequencies at same timestamp; all invariants and independent reference floor. Test maximum supply/weight, every getter and all six exact event arguments.
- Invalid token configuration and metadata; exact receipts, false/revert, insufficient balance/approval, direct transfers before/during/after, failed start permits retry. Outgoing transfer failures propagate; withdrawal never calls RWD and claim never calls STK, including balance reads. Before/after assert balances, accounting and events on failure.
- Same timestamp claim/withdraw and two mature withdrawals in reversed order: compare exact-scenario final balances/accounting/event parameters (event ordering follows calls). Full pause no participants; fixed Admin participates as normal user.

Implementation: W≤2×10²⁸; elapsed×rewardRate≤10²⁴. Use Math.mulDiv once for cumulative entitlement. Use cumulative claimed and frozen entitlement for withdrawn positions. Exact receipt registration follows successful transfer, payout ledger before external transfer. All six writes share nonReentrant; failure rolls back.

## Planned Repository Structure

```text
Staking/
├── README.md
├── staking产品设计.md
├── src/
│   └── StakingRewards.sol
├── test/
│   └── StakingRewards.t.sol
└── foundry.toml (pending)
```

The source and single test file are initialized as empty files. Test asset fixtures and failure mocks belong in that same test file; no implementation, test pass or deployment is claimed. Foundry configuration and dependencies must be supplied before compilation. The intended verification commands are:

```bash
forge build
forge test
forge test -vvv
forge test --gas-report
```

## Risks and Design Boundaries

The single business contract accepts two independent deployed ERC-20 assets. The V1 model assumes ordinary, fixed-supply ERC-20 tokens with exact transfers and no blacklist, pause, transfer fees or external transfer callbacks. Constructor metadata checks do not certify arbitrary tokens. It deliberately retains expired position weights until withdrawal. A 30-day position can remain eligible for another 335 days after maturity, so the relative multiplier is the only additional incentive for a longer lock. A withdrawal does not increase other participants’ reward share; unused allocation remains unallocated.

There is no campaign cancellation, renewal, supplementary funding or recovery function for direct token transfers or unused rewards; these amounts can remain permanently in the contract. The fixed administrator controls enrollment availability and is trusted to schedule and operate the campaign responsibly. The administrator may be an EOA or multisig address. Loss of admin access can prevent resumption of enrollment but cannot prevent otherwise valid withdrawals or claims. The design is not yet audited or production deployed.

## References

- [Product design (中文)](staking产品设计.md)
- [Synthetix SIP-68](https://github.com/Synthetixio/SIPs/blob/master/content/sips/sip-68.md) — configurable reward-duration model.
- [Credefi ProfitShare](https://www.credefi.io/news/how-to-calculate-your-earnings-in-credefis-profitshare-pool) — time-weighted reward allocation.
- [ChainGPT staking pools](https://help.chaingpt.org/article/chaingpt-pad-staking-pools) — lock-tier and point-multiplier design.
- [Uniswap V3 liquidity mining](https://developers.uniswap.org/docs/protocols/v3/concepts/liquidity-mining) — bounded incentives with defined funding and time windows.
