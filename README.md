# Fixed-Term Staking Rewards

A single-campaign ERC-20 staking protocol with time-locked principal, tier-weighted rewards, and a pre-funded annual reward budget.

**Status:** V1.1 protocol specification, revised 2026-12-03; contract implementation and verification are pending.

**Engineering portfolio focus:** Solidity contract interfaces, ERC-20 custody, time-dependent accounting, reward-index precision, state transitions and acceptance invariants. No contract build, test execution or deployment result is claimed. Start with the reward model, interface, and testing requirements below.

## Overview

Participants deposit STK during a seven-day enrollment window and select a fixed lock tier. All positions begin accruing RWD at the same reward start timestamp. Rewards are distributed proportionally to active stake weight over time; users may claim rewards independently of withdrawing principal. Once their selected lock matures, users may withdraw all principal even before the campaign ends; earned but unclaimed rewards remain claimable, and no further rewards accrue after withdrawal.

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
| Reward index precision | 10³⁶ |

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
    Pool --- Ledger[Global reward index and user positions]
```

- **STK:** fixed-supply staking asset.
- **RWD:** independent fixed-supply reward asset.
- **StakingRewards:** non-upgradeable custody and reward accounting contract.
- **Foundry / Anvil:** intended local development and verification environment.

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
- Register the actual principal received, selected multiplier, active weight and maturity.
- Verify exact receipt of STK. No top-ups, partial withdrawals, or early withdrawals (withdrawals before lock maturity).

### 3. Rewards and Claims

- Accrue rewards only inside the reward window and only when active weight is nonzero.
- Allocate each interval's emissions by relative active weight.
- Keep earned rewards separate from principal and allow independent claims.
- Reject claims with no available rewards. A claim at the same timestamp does not create new rewards.
- Stop accrual at rewardEnd; previously earned rewards remain claimable.

### 4. Withdrawal

- Require an existing position and a timestamp at or after its lock maturity, regardless of whether the reward campaign has ended. Before maturity, revert with StillLocked().
- Settle the user's earned rewards and remove their principal and active weight.
- Return the full STK principal; settle rewards through the earlier of withdrawal time and rewardEnd, preserve unpaid earned rewards for separate claims, and stop accruing new rewards for the withdrawn position. No earned rewards are forfeited.
- Preserve the historical tier, maturity and permanent participation marker.
- An expired position retains its original recorded weight until withdrawal. At rewardEnd emissions stop; principal and recorded weights stay intact until withdrawal. Withdrawals do not claim rewards automatically or call RWD; claims do not call STK. A failure transferring one asset must not prevent an otherwise valid operation involving only the other.

### 5. Administration

- The administrator participates under the same rules as other users; both EOAs and contracts may stake. Only the fixed administrator may pause or resume enrollment after funding and before rewardStart.
- Repeated pause or resume in the wrong state must revert.
- Pause must not prevent claims or mature withdrawals.
- No administrator-controlled asset withdrawal, upgrade, ownership transfer, campaign renewal or parameter update.

### Withdrawal and Reward Entitlement

For a 90-day position, the following times are measured from rewardStart:

| Withdrawal time | Principal | Reward entitlement |
|---|---|---|
| Day 60 | Reverts: lock has not matured | Earned rewards remain independently claimable |
| Day 90 | Full STK returned | Earned rewards through withdrawal remain claimable |
| Day 180 (if still staked) | Full STK returned | Includes eligible rewards earned after lock maturity |
| Day 365 or later | Full STK returned | Accrual capped at rewardEnd; unpaid earned rewards remain claimable |
| After withdrawal | Principal and recorded weight are zero | No new accrual; previously earned unpaid rewards remain claimable |

If all users select the 30-day tier and withdraw at maturity, the pool stops allocating new rewards for the remaining 335 days because totalWeight is zero. At the example rate, the first 30 days have a theoretical emission of 5,184 RWD (subject to rounding); the remaining 57,888 RWD is unallocated. Outstanding earned rewards remain reserved for their owners and can be claimed independently after withdrawal.

## Reward Model

The internal weight uses the smallest token unit multiplied by the tier's basis points. Display weights are the corresponding token amounts multiplied by the multiplier. The reward pool emits a fixed amount per effective second:

```text
weight = principalWei × multiplierBps
rewardRate = fundedBudget / 31,536,000
intervalEmission = effectiveSeconds × rewardRate
userIntervalReward = intervalEmission × userWeight / totalWeight
```

Maintain a global cumulative reward index and individual settlement checkpoints. Initialize the last update time to rewardStart; before funding, earned returns zero. Clamp effective time to [rewardStart, rewardEnd]. Use consistent downward rounding and full-precision arithmetic. Settle existing entitlements before changing active weights. A zero-weight interval does not accumulate distributable rewards. Accounting operations must not iterate over participants.

For precision P = 10³⁶, the index increment is floor(intervalEmission × P / totalWeight). A position is settled using floor(weight × indexDelta / P). Both stages round down; fractional remainders are not carried forward. Tiny rewards may round to zero. A failed claim must not change the index or timestamp. The exact-result criterion applies only where every relevant division is exact, not merely where the ideal allocation is an integer. Claim frequency may affect rounding within the specified bound.

### Worked Example

Alice and Bob each deposit 100 STK during enrollment. Alice chooses 30 days (110 display weight), Bob chooses 365 days (200 display weight). For the first 15,500 seconds of the reward period:

| | Alice | Bob |
|---|---:|---:|
| Principal | 100 STK | 100 STK |
| Display weight | 110 | 200 |
| Share of the 31 RWD emission | 11 RWD | 20 RWD |

After Alice withdraws at maturity, Bob receives the emissions for subsequent intervals while he is the sole active participant. Alice may still claim any unpaid rewards. Multipliers determine relative allocation, not a guaranteed APY.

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

Amounts are denominated in smallest token units; weights exposed by getters and events use the internal weight representation. Unregistered positions return zero values. All campaign timestamps, funding, rates and accounting values start at zero; paused and hasStaked start false. Read-only queries do not mutate state. Historical maturity and multiplier remain readable after withdrawal.

## Required Events

```solidity
event CampaignScheduled(address indexed admin, uint256 budget,
    uint256 enrollmentStart, uint256 rewardStart, uint256 rewardEnd,
    uint256 rewardRate);
event Staked(address indexed user, uint256 amount, uint8 tier,
    uint256 weight, uint256 unlockTime);
event Withdrawn(address indexed user, uint256 amount, uint256 weight);
event RewardClaimed(address indexed user, uint256 amount);
event Paused(address indexed admin);
event Unpaused(address indexed admin);
```

## Required Errors

| Operation | Custom errors in validation order |
|---|---|
| Constructor | InvalidConfiguration() |
| start | Unauthorized(), AlreadyFunded(), InvalidBudget(), ReceiptMismatch() |
| stake | NotFunded(), AlreadyStaked(), EnrollmentNotStarted(), EnrollmentClosed(), StakingPaused(), InvalidAmount(), InvalidTier(), ReceiptMismatch() |
| claim | NotFunded(), NoReward() |
| withdraw | NoPosition(), StillLocked() |
| pause | Unauthorized(), NotFunded(), EnrollmentClosed(), AlreadyPaused() |
| unpause | Unauthorized(), NotFunded(), EnrollmentClosed(), NotPaused() |

Token transfer failures propagate through the token/SafeERC20. Failed operations leave balances, events and accounting unchanged. All six state-changing entry points share a reentrancy guard; guard failures precede business validation. Unauthorized administration and duplicate participation take precedence as listed; withdrawals and claims pay only the caller.

## Implementation Constraints

- Solidity ^0.8.28; OpenZeppelin Contracts v5.1.0.
- Use IERC20, SafeERC20 and ReentrancyGuard for token custody and protected state-changing flows.
- Validate permissions and conditions before committing economic changes; maintain consistent accounting around external transfers.
- No participant enumeration in production accounting.
- No minting authority for the staking pool, extra reward periods, NFT bonuses, compounding, or upgrade mechanisms.

## Testing Requirements

| Area | Acceptance criteria |
|---|---|
| Funding | Valid budget, timestamp setup, exact receipt, duplicate funding, invalid budgets and unauthorized calls |
| Enrollment | Opening and closing boundaries, all four tiers, minimum amount, invalid tier, repeated deposits |
| Rewards | Zero accrual during enrollment, identical accrual regardless of enrollment time, weighted allocations, zero-weight intervals, end-of-period cutoff |
| Withdrawal | Each tier's maturity boundary, full principal return, retained historical rewards, permanent participation restriction |
| Administration | Pause/resume rules, correct errors, claims and mature withdrawal remain available |
| Observability | All public getters, five lifecycle states, pause flag and six complete events |
| Accounting | Principal and weight equality, reward solvency, precision and balance conservation |

Invariants over all test participants:

```text
totalPrincipal = sum(principalOf(user))
totalWeight = sum(weightOf(user))
STK balance held by pool >= totalPrincipal
totalPaid + sum(earned(user)) <= fundedBudget
RWD balance held by pool >= fundedBudget - totalPaid
```

Exact-index and exact-settlement scenarios must match hand-calculated results. For non-exact cases, compare paid plus pending rewards with an independent rational reference, allowing only the documented K+M wei aggregate loss bound (K nonzero-weight index intervals, M user settlements including final previews). Per-user loss is bounded by K+M_i wei. No overpayment is allowed.

### Boundary Cases

- Verify minimum and maximum divisible budgets and adjacent invalid values; minimum stake minus/at/plus one wei.
- Check all five lifecycle states against every operation, including compound-error priority and pauses that persist beyond enrollment.
- No participants (including enrollment paused throughout), all users withdrawing after their respective lock maturities but before rewardEnd, and unwithdrawn principal at rewardEnd. For the all-30-day case, verify full principal return, totalPrincipal and totalWeight become zero, totalPaid is unchanged by withdrawal, earned is preserved and frozen until claimed, and subsequent claims pay that exact stored entitlement. Unallocated budget remains in the pool.
- At rewardStart−1, rewardStart, rewardStart+1 and rewardEnd−1, rewardEnd, rewardEnd+1, verify time and reward behavior.
- Check claim/withdraw and two mature withdrawals in either order at the same timestamp using an exact scenario; pause/stake ordering, independent asset failure, and no reward for unregistered users. Verify sole 365-day participant over the full window within the rounding bound.
- Compare rounding for different settlement frequencies and minimum emissions; check maximum supply/weight, invalid token configurations and direct token transfers.
- Full expected-result matrix and detailed numeric acceptance criteria: [protocol specification](staking产品设计.md#61-终审补充关键边界矩阵).

## Planned Repository Structure

```text
Staking/
├── README.md
├── staking产品设计.md
├── src/
│   ├── StakingRewards.sol
│   └── FixedSupplyToken.sol
├── test/
│   └── StakingRewards.t.sol
└── foundry.toml
```

The source files and test configuration will be added during implementation. Once available, the intended verification commands are:

```bash
forge build
forge test
forge test -vvv
forge test --gas-report
```

## Risks and Design Boundaries

The V1 model assumes ordinary, fixed-supply ERC-20 tokens with exact transfers and no blacklist, pause, transfer fees or external transfer callbacks. Constructor metadata checks do not certify arbitrary tokens. It deliberately retains expired position weights until withdrawal. A 30-day position can remain eligible for another 335 days after maturity, so the relative multiplier is the only additional incentive for a longer lock.

There is no campaign cancellation, renewal, supplementary funding or recovery function for direct token transfers or unused rewards; these amounts can remain permanently in the contract. The fixed administrator controls enrollment availability and is trusted to schedule and operate the campaign responsibly. The administrator may be an EOA or multisig address. Loss of admin access can prevent resumption of enrollment but cannot prevent otherwise valid withdrawals or claims. The design is not yet audited or production deployed.

## References

- [Detailed protocol specification (中文)](staking产品设计.md)
- [Synthetix SIP-68](https://github.com/Synthetixio/SIPs/blob/master/content/sips/sip-68.md) — configurable reward-duration model.
- [Credefi ProfitShare](https://www.credefi.io/news/how-to-calculate-your-earnings-in-credefis-profitshare-pool) — time-weighted reward allocation.
- [ChainGPT staking pools](https://help.chaingpt.org/article/chaingpt-pad-staking-pools) — lock-tier and point-multiplier design.
- [Uniswap V3 liquidity mining](https://developers.uniswap.org/docs/protocols/v3/concepts/liquidity-mining) — bounded incentives with defined funding and time windows.
