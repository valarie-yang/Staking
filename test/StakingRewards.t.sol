// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {StakingRewards} from "../src/StakingRewards.sol";

// Test-only ERC-20, issued once. Deploy one instance for STK and one for RWD.
contract FixedSupplyToken is ERC20 {
    constructor(string memory name_, string memory symbol_, address recipient) ERC20(name_, symbol_) {
        _mint(recipient, 1_000_000 * 1e18);
    }
}

contract WrongDecimalsToken is FixedSupplyToken {
    constructor(address recipient) FixedSupplyToken("Wrong decimals", "DEC", recipient) {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

contract WrongSupplyToken is ERC20 {
    constructor(address recipient) ERC20("Wrong supply", "SUP") {
        _mint(recipient, 1e18);
    }
}

contract MalformedMetadataToken {
    fallback() external {
        assembly ("memory-safe") {
            mstore(0, 18)
            return(31, 1)
        }
    }
}

contract RevertingMetadataToken is FixedSupplyToken {
    constructor(address recipient) FixedSupplyToken("Reverting metadata", "REV", recipient) {}

    function decimals() public pure override returns (uint8) {
        revert();
    }
}

contract MalformedSupplyToken is FixedSupplyToken {
    constructor(address recipient) FixedSupplyToken("Malformed supply", "MAL", recipient) {}

    function totalSupply() public pure override returns (uint256) {
        assembly ("memory-safe") {
            mstore(0, 1)
            return(31, 1)
        }
    }
}

contract NoMetadataToken {}

// Fault fixture for exact receipts and payout rollback. No callback behavior.
contract FaultToken is FixedSupplyToken {
    enum Mode {
        Normal,
        ReturnFalse,
        RevertTransfer,
        ShortReceipt,
        MoveThenFalse,
        DecreasingReceipt
    }
    error DeliberateFailure();
    Mode private _incoming;
    Mode private _outgoing;
    bool private _rejectBalanceReads;

    constructor(address recipient) FixedSupplyToken("Fault fixture", "FLT", recipient) {}

    function setModes(Mode incoming, Mode outgoing) external {
        _incoming = incoming;
        _outgoing = outgoing;
    }

    function setRejectBalanceReads(bool value) external {
        _rejectBalanceReads = value;
    }

    function balanceOf(address account) public view override returns (uint256) {
        if (_rejectBalanceReads) revert DeliberateFailure();
        return super.balanceOf(account);
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (_outgoing == Mode.MoveThenFalse) {
            super.transfer(to, amount);
            return false;
        }
        if (_outgoing == Mode.ReturnFalse) return false;
        if (_outgoing == Mode.RevertTransfer) revert DeliberateFailure();
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (_incoming == Mode.DecreasingReceipt) {
            // Test fixture: model an anomalous fall in the recipient balance.
            _burn(to, 1);
            return true;
        }
        if (_incoming == Mode.ReturnFalse) return false;
        if (_incoming == Mode.RevertTransfer) revert DeliberateFailure();
        if (_incoming == Mode.ShortReceipt) amount -= 1;
        return super.transferFrom(from, to, amount);
    }
}

// Defensive guard assertion: all nested calls intentionally fail business checks
// if reached. This fixture only checks the guard selector; unexpected results revert.
contract GuardAssertionToken is FixedSupplyToken {
    error UnexpectedGuardResult(uint256 index, bytes result);
    StakingRewards private _pool;
    bool private _propagate;

    constructor(address recipient) FixedSupplyToken("Guard assertion fixture", "GRD", recipient) {}

    function configure(StakingRewards pool, bool propagate) external {
        _pool = pool;
        _propagate = propagate;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        _assertGuard();
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        _assertGuard();
        return super.transferFrom(from, to, amount);
    }

    function _assertGuard() private {
        if (address(_pool) == address(0)) return;
        bytes[6] memory invalidCalls = [
            abi.encodeCall(StakingRewards.start, (0)),
            abi.encodeCall(StakingRewards.stake, (0, 255)),
            abi.encodeCall(StakingRewards.claim, ()),
            abi.encodeCall(StakingRewards.withdraw, ()),
            abi.encodeCall(StakingRewards.pause, ()),
            abi.encodeCall(StakingRewards.unpause, ())
        ];
        bytes memory expected = abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        for (uint256 i; i < invalidCalls.length; ++i) {
            (bool ok, bytes memory data) = address(_pool).call(invalidCalls[i]);
            if (ok || keccak256(data) != keccak256(expected)) revert UnexpectedGuardResult(i, data);
            if (_propagate && i == invalidCalls.length - 1) {
                assembly ("memory-safe") { revert(add(data, 32), mload(data)) }
            }
        }
    }
}

// Observe the public ledger at the instant a payout starts.
contract PayoutObserver is FixedSupplyToken {
    StakingRewards private _observedPool;
    uint256 public principal;
    uint256 public weight;
    uint256 public activePrincipal;
    uint256 public activeWeight;
    uint256 public registeredWeight;
    uint256 public pending;
    uint256 public paid;

    constructor(address recipient) FixedSupplyToken("Payout observer", "OBS", recipient) {}

    function observe(StakingRewards pool) external {
        _observedPool = pool;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        StakingRewards pool = _observedPool;
        if (msg.sender == address(pool)) {
            (, principal, weight,,) = pool.positionOf(to);
            activePrincipal = pool.totalPrincipal();
            activeWeight = pool.totalWeight();
            registeredWeight = pool.enrollmentWeight();
            pending = pool.earned(to);
            paid = pool.totalPaid();
        }
        return super.transfer(to, amount);
    }
}

contract StakingAccount {
    function fund(StakingRewards pool, ERC20 rwd, uint256 budget) external {
        rwd.approve(address(pool), budget);
        pool.start(budget);
    }

    function stake(StakingRewards pool, ERC20 stk, uint256 amount, uint8 tier) external {
        stk.approve(address(pool), amount);
        pool.stake(amount, tier);
    }

    function pause(StakingRewards pool) external {
        pool.pause();
    }

    function unpause(StakingRewards pool) external {
        pool.unpause();
    }

    function claim(StakingRewards pool) external {
        pool.claim();
    }

    function withdraw(StakingRewards pool) external {
        pool.withdraw();
    }
}

contract StakingRewardsTest is Test {
    uint256 private constant SUPPLY = 1_000_000 * 1e18;
    uint256 private constant BUDGET = 63_072 * 1e18;
    uint256 private constant RATE = 2e15;
    uint256 private constant REWARD_DURATION = 365 days;
    uint256 private constant MAX_BUDGET = (SUPPLY / REWARD_DURATION) * REWARD_DURATION;
    uint256 private constant STAKE = 100 * 1e18;
    uint256 private constant W_ALICE = STAKE * 11_000;
    uint256 private constant W_BOB = STAKE * 20_000;
    uint256 private constant T = 1_800_000_000;

    address private admin;
    address private alice;
    address private bob;
    FixedSupplyToken private stk;
    FixedSupplyToken private rwd;
    StakingRewards private staking;

    event CampaignScheduled(
        address indexed admin,
        uint256 budget,
        uint256 enrollmentStart,
        uint256 rewardStart,
        uint256 rewardEnd,
        uint256 rewardRate
    );
    event Staked(address indexed user, uint256 amount, uint8 tier, uint256 weight, uint256 unlockTime);
    event Withdrawn(address indexed user, uint256 amount, uint256 weight);
    event RewardClaimed(address indexed user, uint256 amount);

    function setUp() public {
        vm.warp(T - 1);
        admin = makeAddr("admin");
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        stk = new FixedSupplyToken("Staking Token", "STK", admin);
        rwd = new FixedSupplyToken("Reward Token", "RWD", admin);
        staking = new StakingRewards(address(stk), address(rwd), admin);
    }

    // Helpers prepare inputs; the tests below decide what to assert.
    function _fund(StakingRewards pool, ERC20 token, uint256 budget) private {
        vm.startPrank(admin);
        token.approve(address(pool), budget);
        pool.start(budget);
        vm.stopPrank();
    }

    function _prepareStake(StakingRewards pool, ERC20 token, address user, uint256 amount) private {
        vm.prank(admin);
        token.transfer(user, amount);
        vm.prank(user);
        token.approve(address(pool), amount);
    }

    function _stake(address user, uint256 amount, uint8 tier) private {
        _prepareStake(staking, stk, user, amount);
        vm.prank(user);
        staking.stake(amount, tier);
    }

    function _startAndStakeTwo() private {
        vm.warp(T);
        _fund(staking, rwd, BUDGET);
        _stake(alice, STAKE, 0);
        _stake(bob, STAKE, 3);
    }

    function _checkTiers() private view {
        uint256[4] memory locks = [uint256(30 days), 90 days, 180 days, 365 days];
        uint256[4] memory multipliers = [uint256(11_000), 13_000, 15_000, 20_000];
        for (uint8 tier; tier < 4; ++tier) {
            (uint256 duration, uint256 multiplier) = staking.tierConfig(tier);
            assertEq(duration, locks[tier]);
            assertEq(multiplier, multipliers[tier]);
        }
    }

    // T01: deployment and ERC-20 fixture basics.
    function test_InitialConfigurationAndEmptyPosition() public view {
        assertEq(staking.stakingToken(), address(stk));
        assertEq(staking.rewardToken(), address(rwd));
        assertEq(staking.admin(), admin);
        assertEq(staking.status(), 0);
        assertFalse(staking.paused());
        assertEq(staking.fundedBudget(), 0);
        assertEq(staking.totalPaid(), 0);
        assertEq(staking.rewardRate(), 0);
        assertEq(staking.enrollmentStart(), 0);
        assertEq(staking.rewardStart(), 0);
        assertEq(staking.rewardEnd(), 0);
        assertEq(staking.totalPrincipal(), 0);
        assertEq(staking.totalWeight(), 0);
        assertEq(staking.enrollmentWeight(), 0);
        assertEq(staking.earned(alice), 0);
        _assertPosition(alice, false, 0, 0, 0, 0);
    }

    function test_FixedSupplyAndFiniteAllowance() public {
        assertEq(stk.totalSupply(), SUPPLY);
        assertEq(rwd.totalSupply(), SUPPLY);
        assertEq(stk.decimals(), 18);
        assertEq(rwd.decimals(), 18);
        assertEq(stk.balanceOf(admin), SUPPLY);
        assertEq(rwd.balanceOf(admin), SUPPLY);
        _assertFixedSupplyTokenBehavior(stk);
        _assertFixedSupplyTokenBehavior(rwd);
        vm.expectRevert(abi.encodeWithSignature("ERC20InvalidReceiver(address)", address(0)));
        new FixedSupplyToken("Zero", "ZERO", address(0));
    }

    function _assertFixedSupplyTokenBehavior(FixedSupplyToken asset) private {
        vm.startPrank(admin);
        asset.transfer(alice, 5e18);
        asset.approve(bob, 3e18);
        vm.stopPrank();
        vm.prank(bob);
        asset.transferFrom(admin, alice, 2e18);
        assertEq(asset.allowance(admin, bob), 1e18);
        assertEq(asset.balanceOf(alice), 7e18);
        assertEq(asset.totalSupply(), SUPPLY);
        (bool mintAvailable,) = address(asset).call(abi.encodeWithSignature("mint(address,uint256)", alice, 1));
        assertFalse(mintAvailable);
    }

    // Keep deployment inside an external call so a reverted CREATE cannot
    // terminate the enclosing test before the next configuration is checked.
    function deployPool(address principal, address reward, address manager) external {
        new StakingRewards(principal, reward, manager);
    }

    function _rejectConfiguration(address principal, address reward, address manager) private {
        vm.expectRevert(StakingRewards.InvalidConfiguration.selector);
        this.deployPool(principal, reward, manager);
    }

    function _rejectEitherAsset(address invalidAsset) private {
        _rejectConfiguration(invalidAsset, address(rwd), admin);
        _rejectConfiguration(address(stk), invalidAsset, admin);
    }

    function test_RejectsInvalidTokenAddresses() public {
        _rejectEitherAsset(address(0));
        _rejectEitherAsset(alice);
        _rejectConfiguration(address(stk), address(stk), admin);
    }

    function test_RejectsZeroAdminAsInvalidConfiguration() public {
        _rejectConfiguration(address(stk), address(rwd), address(0));
    }

    function test_RejectsWrongPrecisionOnEitherAsset() public {
        _rejectEitherAsset(address(new WrongDecimalsToken(admin)));
    }

    function test_RejectsWrongSupplyOnEitherAsset() public {
        _rejectEitherAsset(address(new WrongSupplyToken(admin)));
    }

    // An external read or ABI decoding failure can revert with no error data.
    function _rejectUnreadableAsset(address asset) private {
        vm.expectRevert();
        this.deployPool(asset, address(rwd), admin);
        vm.expectRevert();
        this.deployPool(address(stk), asset, admin);
    }

    function test_RejectsMissingMetadataOnEitherAsset() public {
        _rejectUnreadableAsset(address(new NoMetadataToken()));
    }

    function test_RejectsRevertingDecimalsOnEitherAsset() public {
        _rejectUnreadableAsset(address(new RevertingMetadataToken(admin)));
    }

    function test_RejectsMalformedDecimalsOnEitherAsset() public {
        _rejectUnreadableAsset(address(new MalformedMetadataToken()));
    }

    function test_RejectsMalformedSupplyOnEitherAsset() public {
        _rejectUnreadableAsset(address(new MalformedSupplyToken(admin)));
    }

    // T02: funding and exact campaign boundaries.
    function test_FundingOpensEnrollmentImmediatelyAndEmitsSchedule() public {
        assertEq(block.timestamp, T - 1);
        assertEq(staking.status(), 0);
        assertEq(staking.enrollmentStart(), 0);
        assertEq(staking.rewardStart(), 0);
        assertEq(staking.rewardEnd(), 0);
        vm.expectRevert(StakingRewards.NotFunded.selector);
        vm.prank(alice);
        staking.stake(STAKE, 0);
        vm.warp(T);
        vm.prank(admin);
        rwd.approve(address(staking), BUDGET);

        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit CampaignScheduled(admin, BUDGET, T, T + 7 days, T + 7 days + 365 days, RATE);
        vm.prank(admin);
        staking.start(BUDGET);

        assertEq(staking.status(), 1);
        assertEq(staking.fundedBudget(), BUDGET);
        assertEq(staking.rewardRate(), RATE);
        assertEq(staking.enrollmentStart(), T);
        assertEq(staking.rewardStart(), T + 7 days);
        assertEq(staking.rewardEnd(), T + 7 days + 365 days);
        assertEq(rwd.balanceOf(address(staking)), BUDGET);
        _stake(alice, STAKE, 0);
        vm.warp(T + 1);
        assertEq(staking.status(), 1);
        _stake(bob, STAKE, 3);
    }

    function test_MinimumBudgetSetsRateToOne() public {
        _fund(staking, rwd, REWARD_DURATION);
        assertEq(staking.rewardRate(), 1);
        _stake(alice, STAKE, 0);
        vm.warp(staking.rewardStart() + 1);
        assertEq(staking.earned(alice), 1);
    }

    function test_MaximumBudgetAndWeight() public {
        _fund(staking, rwd, MAX_BUDGET);
        assertEq(staking.rewardRate(), 31_709_791_983_764_586);
        _stake(alice, SUPPLY, 3);
        assertEq(staking.totalWeight(), 2e28);
        vm.warp(staking.rewardEnd());
        assertEq(staking.earned(alice), MAX_BUDGET);
    }

    function test_RejectsInvalidBudgetsWithoutStarting() public {
        uint256[7] memory invalid = [
            uint256(0),
            REWARD_DURATION - 1,
            REWARD_DURATION + 1,
            MAX_BUDGET + 1,
            MAX_BUDGET + REWARD_DURATION,
            SUPPLY,
            SUPPLY + 1
        ];
        for (uint256 i; i < invalid.length; ++i) {
            vm.expectRevert(StakingRewards.InvalidBudget.selector);
            vm.prank(admin);
            staking.start(invalid[i]);
        }
        assertEq(staking.fundedBudget(), 0);
        assertEq(staking.status(), 0);
    }

    function test_UnauthorizedStartBeforeBudgetValidationAndNoSecondFunding() public {
        vm.expectRevert(StakingRewards.Unauthorized.selector);
        vm.prank(alice);
        staking.start(0);
        _fund(staking, rwd, BUDGET);
        vm.expectRevert(StakingRewards.AlreadyFunded.selector);
        vm.prank(admin);
        staking.start(0);
    }

    function test_StartAllowanceAndBalanceFailuresStillAllowRetry() public {
        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", address(staking), 0, BUDGET)
        );
        vm.prank(admin);
        staking.start(BUDGET);
        vm.startPrank(admin);
        rwd.transfer(alice, SUPPLY);
        rwd.approve(address(staking), BUDGET);
        vm.expectRevert(abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", admin, 0, BUDGET));
        staking.start(BUDGET);
        vm.stopPrank();
        assertEq(staking.fundedBudget(), 0);
        assertEq(staking.enrollmentStart(), 0);
        vm.prank(alice);
        rwd.transfer(admin, BUDGET);
        _fund(staking, rwd, BUDGET);
        assertEq(staking.fundedBudget(), BUDGET);
    }

    function test_RewardWindowAndLastSecondEnrollment() public {
        _fund(staking, rwd, BUDGET);
        uint256 start = staking.rewardStart();
        uint256 end = staking.rewardEnd();
        vm.warp(start - 1);
        _stake(alice, STAKE, 3);
        _assertPosition(alice, true, STAKE, W_BOB, 20_000, end);
        assertEq(staking.status(), 1);
        assertEq(staking.earned(alice), 0);
        vm.warp(start);
        _assertClosedForFreshStake();
        assertEq(staking.status(), 2);
        assertEq(staking.earned(alice), 0);
        vm.warp(start + 1);
        _assertClosedForFreshStake();
        assertEq(staking.status(), 2);
        assertEq(staking.earned(alice), RATE);
        assertEq(staking.earned(bob), 0);
        vm.warp(end - 1);
        _assertClosedForFreshStake();
        assertEq(staking.status(), 2);
        assertEq(staking.earned(alice), BUDGET - RATE);
        vm.expectRevert(StakingRewards.StillLocked.selector);
        vm.prank(alice);
        staking.withdraw();
        vm.warp(end);
        _assertClosedForFreshStake();
        assertEq(staking.status(), 3);
        assertEq(staking.earned(alice), BUDGET);
        _assertPosition(alice, true, STAKE, W_BOB, 20_000, end);
        _assertAccounting(STAKE, W_BOB, W_BOB);
        vm.warp(end + 1);
        _assertClosedForFreshStake();
        assertEq(staking.status(), 3);
        assertEq(staking.earned(alice), BUDGET);
        _assertPosition(alice, true, STAKE, W_BOB, 20_000, end);
        _assertAccounting(STAKE, W_BOB, W_BOB);
        vm.warp(end + 30 days);
        assertEq(rwd.balanceOf(alice), 0);
        assertEq(staking.earned(alice), BUDGET);
        _claimWithLog(alice, BUDGET);
        assertEq(rwd.balanceOf(alice), BUDGET);
        assertEq(staking.totalPaid(), BUDGET);
        assertEq(staking.earned(alice), 0);
        _assertPosition(alice, true, STAKE, W_BOB, 20_000, end);
        _assertAccounting(STAKE, W_BOB, W_BOB);
        vm.prank(alice);
        staking.withdraw();
        assertEq(stk.balanceOf(alice), STAKE);
        _assertPosition(alice, true, 0, 0, 20_000, end);
        _assertAccounting(0, 0, W_BOB);
    }

    // T03 and T04: tier configuration, identity, and enrollment pause behavior.
    function test_AllTierIdsBeforeFundingAndAcrossLifecycle() public {
        _checkTiers();
        for (uint256 i = 4; i <= type(uint8).max; ++i) {
            vm.expectRevert(StakingRewards.InvalidTier.selector);
            staking.tierConfig(uint8(i));
        }
        _fund(staking, rwd, BUDGET);
        _checkTiers();
        vm.prank(admin);
        staking.pause();
        _checkTiers();
        vm.prank(admin);
        staking.unpause();
        _stake(alice, STAKE, 0);
        vm.warp(staking.rewardStart() + 30 days);
        _checkTiers();
        vm.prank(alice);
        staking.withdraw();
        _checkTiers();
        vm.warp(staking.rewardEnd());
        _checkTiers();
    }

    function test_StakeRecordsFourTiersAndEmitsExactPosition() public {
        _fund(staking, rwd, BUDGET);
        uint256[4] memory locks = [uint256(30 days), 90 days, 180 days, 365 days];
        uint256[4] memory bp = [uint256(11_000), 13_000, 15_000, 20_000];
        uint256 sumWeight;
        for (uint8 tier; tier < 4; ++tier) {
            address user = address(uint160(0x1000 + uint256(tier)));
            uint256 amount = 1e18 + (tier % 2);
            uint256 unlock = staking.rewardStart() + locks[tier];
            uint256 weight = amount * bp[tier];
            _prepareStake(staking, stk, user, STAKE);
            vm.expectEmit(true, false, false, true, address(staking), 1);
            emit Staked(user, amount, tier, weight, unlock);
            vm.prank(user);
            staking.stake(amount, tier);
            _assertPosition(user, true, amount, weight, bp[tier], unlock);
            assertEq(stk.balanceOf(user), STAKE - amount);
            assertEq(stk.allowance(user, address(staking)), STAKE - amount);
            sumWeight += weight;
        }
        assertEq(staking.totalWeight(), sumWeight);
        assertEq(staking.enrollmentWeight(), sumWeight);
        assertEq(staking.totalPrincipal(), 4e18 + 2);
        assertEq(stk.balanceOf(address(staking)), 4e18 + 2);
        uint256 remaining = 4e18 + 2;
        uint256 active = sumWeight;
        for (uint8 tier; tier < 4; ++tier) {
            address user = address(uint160(0x1000 + uint256(tier)));
            uint256 unlock = staking.rewardStart() + locks[tier];
            vm.warp(unlock - 1);
            vm.expectRevert(StakingRewards.StillLocked.selector);
            vm.prank(user);
            staking.withdraw();
            assertEq(staking.totalPrincipal(), remaining);
            assertEq(staking.totalWeight(), active);
            vm.warp(unlock);
            vm.prank(user);
            staking.withdraw();
            _assertPosition(user, true, 0, 0, bp[tier], unlock);
            uint256 removed = 1e18 + (tier % 2);
            remaining -= removed;
            active -= removed * bp[tier];
            assertEq(staking.totalPrincipal(), remaining);
            assertEq(staking.totalWeight(), active);
            assertEq(staking.enrollmentWeight(), sumWeight);
            assertEq(stk.balanceOf(user), STAKE);
        }
        assertEq(staking.totalPrincipal(), 0);
        assertEq(staking.totalWeight(), 0);
        assertEq(staking.enrollmentWeight(), sumWeight);
    }

    function test_InvalidAmountAndTierBeforeTransfers() public {
        _fund(staking, rwd, BUDGET);
        _prepareStake(staking, stk, alice, STAKE);
        uint256[2] memory below = [uint256(0), 1e18 - 1];
        for (uint256 i; i < below.length; ++i) {
            _rejectAction(
                alice, abi.encodeCall(StakingRewards.stake, (below[i], 0)), StakingRewards.InvalidAmount.selector
            );
            _assertPosition(alice, false, 0, 0, 0, 0);
            assertEq(stk.balanceOf(alice), STAKE);
            assertEq(stk.allowance(alice, address(staking)), STAKE);
            assertEq(stk.balanceOf(address(staking)), 0);
            _assertAccounting(0, 0, 0);
        }
        // Amount validation precedes tier validation.
        vm.expectRevert(StakingRewards.InvalidAmount.selector);
        vm.prank(alice);
        staking.stake(1e18 - 1, 4);
        vm.expectRevert(StakingRewards.InvalidTier.selector);
        vm.prank(alice);
        staking.stake(1e18, 4);
        vm.expectRevert(StakingRewards.InvalidTier.selector);
        vm.prank(alice);
        staking.stake(1e18, 255);
        assertEq(staking.totalPrincipal(), 0);
    }

    function test_StakeAllowanceAndBalanceFailures() public {
        _fund(staking, rwd, BUDGET);
        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", address(staking), 0, STAKE)
        );
        vm.prank(alice);
        staking.stake(STAKE, 0);
        vm.startPrank(alice);
        stk.approve(address(staking), STAKE);
        vm.expectRevert(abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", alice, 0, STAKE));
        staking.stake(STAKE, 0);
        vm.stopPrank();
        _assertPosition(alice, false, 0, 0, 0, 0);
    }

    function test_PauseAndResumeEmitUnindexedAccountExactlyOnce() public {
        _fund(staking, rwd, BUDGET);
        vm.recordLogs();
        vm.prank(admin);
        staking.pause();
        _assertPauseLog(staking, "Paused(address)", admin);
        assertTrue(staking.paused());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vm.prank(admin);
        staking.pause();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vm.prank(alice);
        staking.stake(0, 255);
        vm.recordLogs();
        vm.prank(admin);
        staking.unpause();
        _assertPauseLog(staking, "Unpaused(address)", admin);
        assertFalse(staking.paused());
        vm.expectRevert(Pausable.ExpectedPause.selector);
        vm.prank(admin);
        staking.unpause();
        _stake(alice, STAKE, 0);
    }

    function test_AdminPauseDoesNotTrapPrincipalOrRewards() public {
        _fund(staking, rwd, BUDGET);
        _stake(alice, STAKE, 0);
        vm.prank(admin);
        staking.pause();
        vm.expectRevert(StakingRewards.AlreadyStaked.selector);
        vm.prank(alice);
        staking.stake(0, 255);
        uint256 unlock = staking.rewardStart() + 30 days;
        vm.warp(staking.rewardStart());
        _assertClosedForFreshStake();
        vm.expectRevert(StakingRewards.EnrollmentClosed.selector);
        vm.prank(admin);
        staking.pause();
        vm.expectRevert(StakingRewards.EnrollmentClosed.selector);
        vm.prank(admin);
        staking.unpause();
        vm.warp(unlock);
        vm.prank(alice);
        staking.withdraw();
        vm.prank(alice);
        staking.claim();
        assertTrue(staking.paused());
        assertEq(stk.balanceOf(alice), STAKE);
        assertEq(rwd.balanceOf(alice), 5_184e18);
    }

    function test_ActionsBeforeFundingAndAdminAuthorization() public {
        vm.expectRevert(StakingRewards.Unauthorized.selector);
        vm.prank(alice);
        staking.pause();
        vm.expectRevert(StakingRewards.Unauthorized.selector);
        vm.prank(alice);
        staking.unpause();
        vm.expectRevert(StakingRewards.NotFunded.selector);
        vm.prank(admin);
        staking.pause();
        vm.expectRevert(StakingRewards.NotFunded.selector);
        vm.prank(admin);
        staking.unpause();
        vm.expectRevert(StakingRewards.NotFunded.selector);
        vm.prank(alice);
        staking.claim();
        vm.expectRevert(StakingRewards.NoPosition.selector);
        vm.prank(alice);
        staking.withdraw();
    }

    function test_ContractAccountOwnsItsStakeAndReceivesPayouts() public {
        _fund(staking, rwd, BUDGET);
        StakingAccount account = new StakingAccount();
        vm.prank(admin);
        stk.transfer(address(account), STAKE);
        uint256 unlock = staking.rewardStart() + 30 days;
        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit Staked(address(account), STAKE, 0, W_ALICE, unlock);
        vm.prank(alice);
        account.stake(staking, stk, STAKE, 0);
        _assertPosition(address(account), true, STAKE, W_ALICE, 11_000, unlock);
        _assertPosition(alice, false, 0, 0, 0, 0);
        vm.warp(unlock);
        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit RewardClaimed(address(account), 5_184e18);
        vm.prank(alice);
        account.claim(staking);
        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit Withdrawn(address(account), STAKE, W_ALICE);
        vm.prank(alice);
        account.withdraw(staking);
        _assertPosition(address(account), true, 0, 0, 11_000, unlock);
        _assertPosition(alice, false, 0, 0, 0, 0);
        assertEq(rwd.balanceOf(address(account)), 5_184e18);
        assertEq(stk.balanceOf(address(account)), STAKE);
        assertEq(rwd.balanceOf(alice), 0);
        assertEq(stk.balanceOf(alice), 0);
    }

    function test_ContractAdministratorCanFundPauseAndStakeAsParticipant() public {
        StakingAccount account = new StakingAccount();
        StakingRewards pool = new StakingRewards(address(stk), address(rwd), address(account));
        vm.startPrank(admin);
        rwd.transfer(address(account), BUDGET);
        stk.transfer(address(account), STAKE);
        vm.stopPrank();
        assertEq(pool.admin(), address(account));
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit CampaignScheduled(address(account), BUDGET, T - 1, T - 1 + 7 days, T - 1 + 7 days + 365 days, RATE);
        vm.prank(alice);
        account.fund(pool, rwd, BUDGET);
        vm.expectRevert(StakingRewards.Unauthorized.selector);
        vm.prank(alice);
        pool.start(BUDGET);
        vm.expectRevert(StakingRewards.Unauthorized.selector);
        vm.prank(alice);
        pool.pause();
        vm.recordLogs();
        vm.prank(alice);
        account.pause(pool);
        _assertPauseLog(pool, "Paused(address)", address(account));
        vm.expectRevert(StakingRewards.Unauthorized.selector);
        vm.prank(alice);
        pool.unpause();
        vm.recordLogs();
        vm.prank(alice);
        account.unpause(pool);
        _assertPauseLog(pool, "Unpaused(address)", address(account));
        uint256 unlock = pool.rewardStart() + 30 days;
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit Staked(address(account), STAKE, 0, W_ALICE, unlock);
        vm.prank(alice);
        account.stake(pool, stk, STAKE, 0);
        assertEq(pool.totalPrincipal(), STAKE);
        assertEq(pool.totalWeight(), W_ALICE);
        assertEq(
            _positionHash(pool, address(account)), keccak256(abi.encode(true, STAKE, W_ALICE, uint256(11_000), unlock))
        );
        vm.expectRevert(StakingRewards.AlreadyStaked.selector);
        vm.prank(alice);
        account.stake(pool, stk, STAKE, 0);
        vm.warp(unlock);
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit Withdrawn(address(account), STAKE, W_ALICE);
        vm.prank(alice);
        account.withdraw(pool);
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit RewardClaimed(address(account), 5_184e18);
        vm.prank(alice);
        account.claim(pool);
        (bool registered, uint256 principal, uint256 weight, uint256 multiplier, uint256 maturity) =
            pool.positionOf(address(account));
        assertTrue(registered);
        assertEq(principal, 0);
        assertEq(weight, 0);
        assertEq(multiplier, 11_000);
        assertEq(maturity, unlock);
        (bool initiatorRegistered,,,,) = pool.positionOf(alice);
        assertFalse(initiatorRegistered);
        assertEq(stk.balanceOf(alice), 0);
        assertEq(rwd.balanceOf(alice), 0);
        assertEq(stk.balanceOf(address(account)), STAKE);
        assertEq(rwd.balanceOf(address(account)), 5_184e18);
        assertEq(pool.earned(alice), 0);
        vm.expectRevert(StakingRewards.AlreadyStaked.selector);
        vm.prank(alice);
        account.stake(pool, stk, STAKE, 0);
    }

    // T05 and T07: fixed shares, rounding, separate payouts, and accounting.
    function test_ClaimThenWithdrawFreezesRewardAndDoesNotRedistribute() public {
        _startAndStakeTwo();
        uint256 begin = staking.rewardStart();
        uint256 unlock = begin + 30 days;
        vm.warp(begin + 15_500);
        assertEq(staking.earned(alice), 11e18);
        assertEq(staking.earned(bob), 20e18);
        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit RewardClaimed(alice, 11e18);
        vm.prank(alice);
        staking.claim();
        _assertPosition(alice, true, STAKE, W_ALICE, 11_000, unlock);
        assertEq(staking.totalPaid(), 11e18);
        assertEq(rwd.balanceOf(alice), 11e18);
        vm.expectRevert(StakingRewards.NoReward.selector);
        vm.prank(alice);
        staking.claim();
        _assertAccounting(STAKE * 2, W_ALICE + W_BOB, W_ALICE + W_BOB);

        vm.warp(unlock - 1);
        vm.expectRevert(StakingRewards.StillLocked.selector);
        vm.prank(alice);
        staking.withdraw();
        vm.warp(unlock);
        assertEq(staking.earned(alice), 1_839_483_870_967_741_935_483 - 11e18);
        uint256 pending = staking.earned(alice);
        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit Withdrawn(alice, STAKE, W_ALICE);
        vm.recordLogs();
        vm.prank(alice);
        staking.withdraw();
        Vm.Log[] memory entries = vm.getRecordedLogs();
        uint256 poolLogs;
        for (uint256 i; i < entries.length; ++i) {
            if (entries[i].emitter == address(staking)) ++poolLogs;
        }
        assertEq(poolLogs, 1);
        assertEq(stk.balanceOf(alice), STAKE);
        assertEq(rwd.balanceOf(alice), 11e18);
        assertEq(staking.totalPaid(), 11e18);
        _assertPosition(alice, true, 0, 0, 11_000, unlock);
        _assertAccounting(STAKE, W_BOB, W_ALICE + W_BOB);
        vm.expectRevert(StakingRewards.AlreadyStaked.selector);
        vm.prank(alice);
        staking.stake(STAKE, 0);

        vm.warp(unlock + 15_500);
        assertEq(staking.earned(alice), pending);
        assertEq(staking.earned(bob), ((30 days + 15_500) * RATE * 200) / 310);
        vm.prank(alice);
        staking.claim();
        assertEq(staking.earned(alice), 0);
        assertEq(rwd.balanceOf(alice), 11e18 + pending);
        assertEq(staking.totalPaid(), 11e18 + pending);
        assertEq(staking.earned(bob), (uint256(5184e18) * 20 / 31) + 20e18);
        _assertAccounting(STAKE, W_BOB, W_ALICE + W_BOB);
    }

    function test_AllShortTierUsersExitButOutstandingRewardsRemainClaimable() public {
        _fund(staking, rwd, BUDGET);
        _stake(alice, STAKE, 0);
        vm.warp(staking.enrollmentStart() + 1);
        _stake(bob, STAKE, 0);
        vm.warp(staking.rewardStart() + 30 days);
        assertEq(staking.earned(alice), 2_592e18);
        assertEq(staking.earned(bob), 2_592e18);
        vm.prank(alice);
        staking.withdraw();
        vm.prank(bob);
        staking.withdraw();
        _assertTwoShortTierWithdrawals();
        vm.warp(staking.rewardEnd() + 1);
        assertEq(staking.earned(alice), 2_592e18);
        assertEq(staking.earned(bob), 2_592e18);
        _claimWithLog(alice, 2_592e18);
        _claimWithLog(bob, 2_592e18);
        assertEq(rwd.balanceOf(alice), 2_592e18);
        assertEq(rwd.balanceOf(bob), 2_592e18);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.earned(bob), 0);
        assertEq(staking.totalPaid(), 5_184e18);
        assertEq(rwd.balanceOf(address(staking)), 57_888e18);
        _assertAccounting(0, 0, W_ALICE * 2);
    }

    // T05: no participants despite open enrollment.
    function test_OpenEnrollmentWithoutParticipantsKeepsBudget() public {
        _fund(staking, rwd, BUDGET);
        vm.warp(staking.rewardEnd());
        assertFalse(staking.paused());
        assertEq(staking.status(), 3);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.totalPaid(), 0);
        assertEq(rwd.balanceOf(address(staking)), BUDGET);
        _assertAccounting(0, 0, 0);
    }

    function test_EmptyCampaignKeepsBudget() public {
        _fund(staking, rwd, BUDGET);
        vm.prank(admin);
        staking.pause();
        vm.warp(staking.rewardEnd());
        assertEq(staking.status(), 3);
        assertEq(staking.earned(alice), 0);
        assertEq(rwd.balanceOf(address(staking)), BUDGET);
        _assertAccounting(0, 0, 0);
    }

    function test_SmallRewardRoundingIsCumulative() public {
        address carol = makeAddr("carol");
        _fund(staking, rwd, REWARD_DURATION);
        _stake(alice, STAKE, 0);
        _stake(bob, STAKE, 0);
        _stake(carol, STAKE, 0);
        vm.warp(staking.rewardStart() + 1);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.earned(bob), 0);
        assertEq(staking.earned(carol), 0);
        vm.expectRevert(StakingRewards.NoReward.selector);
        vm.prank(alice);
        staking.claim();
        vm.warp(staking.rewardStart() + 3);
        assertEq(staking.earned(alice), 1);
        assertEq(staking.earned(bob), 1);
        assertEq(staking.earned(carol), 1);
        vm.prank(alice);
        staking.claim();
        vm.expectRevert(StakingRewards.NoReward.selector);
        vm.prank(alice);
        staking.claim();
    }

    // T06: direct receipts, exact inputs, failure rollback, and asset separation.
    function test_DirectTransfersDoNotCreatePositionsOrFunding() public {
        vm.startPrank(admin);
        rwd.transfer(address(staking), 13e18);
        stk.transfer(address(staking), 7e18);
        vm.stopPrank();
        _assertPosition(admin, false, 0, 0, 0, 0);
        assertEq(staking.earned(admin), 0);
        assertEq(staking.fundedBudget(), 0);
        assertEq(staking.totalPrincipal(), 0);
        _fund(staking, rwd, BUDGET);
        assertEq(staking.fundedBudget(), BUDGET);
        assertEq(rwd.balanceOf(address(staking)), BUDGET + 13e18);
        _stake(alice, STAKE, 0);
        vm.warp(staking.rewardStart() + 1);
        vm.startPrank(admin);
        rwd.transfer(address(staking), 2e18);
        stk.transfer(address(staking), 2e18);
        vm.stopPrank();
        _assertPosition(admin, false, 0, 0, 0, 0);
        assertEq(staking.earned(admin), 0);
        assertEq(staking.fundedBudget(), BUDGET);
        assertEq(staking.rewardRate(), RATE);
        assertEq(staking.earned(alice), RATE);
        _assertAccounting(STAKE, W_ALICE, W_ALICE);
        assertEq(rwd.balanceOf(address(staking)), BUDGET + 15e18);
        assertEq(stk.balanceOf(address(staking)), STAKE + 9e18);
        vm.warp(staking.rewardEnd());
        vm.startPrank(admin);
        rwd.transfer(address(staking), 1e18);
        stk.transfer(address(staking), 1e18);
        vm.stopPrank();
        _assertPosition(admin, false, 0, 0, 0, 0);
        assertEq(staking.earned(admin), 0);
        assertEq(staking.fundedBudget(), BUDGET);
        _assertAccounting(STAKE, W_ALICE, W_ALICE);
        assertEq(stk.balanceOf(address(staking)), STAKE + 10e18);
        assertEq(rwd.balanceOf(address(staking)), BUDGET + 16e18);
        assertEq(staking.rewardRate(), RATE);
    }

    function test_FundingFailuresAndExactReceiptRollback() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(stk), address(token), admin);
        vm.prank(admin);
        token.approve(address(pool), BUDGET);

        token.setModes(FaultToken.Mode.ReturnFalse, FaultToken.Mode.Normal);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(token)));
        vm.prank(admin);
        pool.start(BUDGET);
        token.setModes(FaultToken.Mode.RevertTransfer, FaultToken.Mode.Normal);
        vm.expectRevert(FaultToken.DeliberateFailure.selector);
        vm.prank(admin);
        pool.start(BUDGET);
        token.setModes(FaultToken.Mode.ShortReceipt, FaultToken.Mode.Normal);
        vm.expectRevert(StakingRewards.ReceiptMismatch.selector);
        vm.prank(admin);
        pool.start(BUDGET);

        assertEq(token.allowance(admin, address(pool)), BUDGET);
        assertEq(token.balanceOf(address(pool)), 0);
        assertEq(token.balanceOf(admin), SUPPLY);
        assertEq(pool.status(), 0);
        assertEq(pool.enrollmentStart(), 0);
        assertEq(pool.rewardStart(), 0);
        assertEq(pool.rewardEnd(), 0);
        assertEq(pool.rewardRate(), 0);
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        _fund(pool, token, BUDGET);
        assertEq(pool.fundedBudget(), BUDGET);
    }

    function test_StakeFailuresDoNotConsumeAllowanceOrRegisterPosition() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(token), address(rwd), admin);
        _fund(pool, rwd, BUDGET);
        _prepareStake(pool, token, alice, STAKE);

        token.setModes(FaultToken.Mode.ReturnFalse, FaultToken.Mode.Normal);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(token)));
        vm.prank(alice);
        pool.stake(STAKE, 0);
        token.setModes(FaultToken.Mode.RevertTransfer, FaultToken.Mode.Normal);
        vm.expectRevert(FaultToken.DeliberateFailure.selector);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        token.setModes(FaultToken.Mode.ShortReceipt, FaultToken.Mode.Normal);
        vm.expectRevert(StakingRewards.ReceiptMismatch.selector);
        vm.prank(alice);
        pool.stake(STAKE, 0);

        (bool hasStaked,,,,) = pool.positionOf(alice);
        assertFalse(hasStaked);
        assertEq(token.balanceOf(alice), STAKE);
        assertEq(token.balanceOf(address(pool)), 0);
        assertEq(token.allowance(alice, address(pool)), STAKE);
        assertEq(pool.totalPrincipal(), 0);
        assertEq(pool.totalWeight(), 0);
        assertEq(pool.enrollmentWeight(), 0);

        // The same user can retry with the original allowance once receipts are exact.
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        (bool joined, uint256 principal, uint256 weight,,) = pool.positionOf(alice);
        assertTrue(joined);
        assertEq(principal, STAKE);
        assertEq(weight, STAKE * 11_000);
        assertEq(token.balanceOf(address(pool)), STAKE);
        assertEq(token.allowance(alice, address(pool)), 0);
    }

    function test_FailedRwdClaimRollsBackAndDoesNotBlockStkWithdrawal() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(stk), address(token), admin);
        _fund(pool, token, BUDGET);
        _prepareStake(pool, stk, alice, STAKE);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        vm.warp(pool.rewardStart() + 30 days);
        uint256 pending = pool.earned(alice);
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.RevertTransfer);
        vm.expectRevert(FaultToken.DeliberateFailure.selector);
        vm.prank(alice);
        pool.claim();
        assertEq(pool.totalPaid(), 0);
        assertEq(pool.earned(alice), pending);
        assertEq(token.balanceOf(alice), 0);
        vm.prank(alice);
        pool.withdraw();
        assertEq(stk.balanceOf(alice), STAKE);
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        vm.prank(alice);
        pool.claim();
        assertEq(token.balanceOf(alice), pending);
    }

    function test_FailedStkWithdrawalRollsBackAndDoesNotBlockRwdClaim() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(token), address(rwd), admin);
        _fund(pool, rwd, BUDGET);
        _prepareStake(pool, token, alice, STAKE);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        vm.warp(pool.rewardStart() + 30 days);
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.ReturnFalse);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(token)));
        vm.prank(alice);
        pool.withdraw();
        (, uint256 principal, uint256 weight,,) = pool.positionOf(alice);
        assertEq(principal, STAKE);
        assertEq(weight, W_ALICE);
        assertEq(pool.totalPrincipal(), STAKE);
        assertEq(pool.totalWeight(), W_ALICE);
        assertEq(token.balanceOf(address(pool)), STAKE);
        vm.warp(block.timestamp + 1);
        vm.prank(alice);
        pool.claim();
        assertEq(rwd.balanceOf(alice), 5_184e18 + RATE);
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        vm.prank(alice);
        pool.withdraw();
        assertEq(token.balanceOf(alice), STAKE);
        assertEq(pool.earned(alice), 0);
    }

    // T06/T07: check the ledger during each payout, before tokens move.
    function test_WithdrawalSettlesPersonalAndGlobalBooksBeforeTransfer() public {
        PayoutObserver asset = new PayoutObserver(admin);
        StakingRewards pool = new StakingRewards(address(asset), address(rwd), admin);
        _fund(pool, rwd, BUDGET);
        _prepareStake(pool, asset, alice, STAKE);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        asset.observe(pool);
        vm.warp(pool.rewardStart() + 30 days);
        vm.prank(alice);
        pool.withdraw();

        assertEq(asset.registeredWeight(), W_ALICE);
        assertEq(asset.principal(), 0, "principal still active at STK payout");
        assertEq(asset.weight(), 0, "weight still active at STK payout");
        assertEq(asset.activePrincipal(), 0);
        assertEq(asset.activeWeight(), 0);
        assertEq(asset.pending(), 5_184e18);
        assertEq(asset.paid(), 0);
        assertEq(asset.balanceOf(alice), STAKE);
    }

    function test_ClaimSettlesPersonalAndGlobalBooksBeforeTransfer() public {
        PayoutObserver asset = new PayoutObserver(admin);
        StakingRewards pool = new StakingRewards(address(stk), address(asset), admin);
        _fund(pool, asset, BUDGET);
        _prepareStake(pool, stk, alice, STAKE);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        asset.observe(pool);
        vm.warp(pool.rewardStart() + 1);
        vm.prank(alice);
        pool.claim();

        assertEq(asset.paid(), RATE);
        assertEq(asset.pending(), 0);
        assertEq(asset.principal(), STAKE);
        assertEq(asset.weight(), W_ALICE);
        assertEq(asset.balanceOf(alice), RATE);
    }

    function test_GuardChecksAllSixEntriesDuringEachTokenInteraction() public {
        GuardAssertionToken guardedStk = new GuardAssertionToken(admin);
        GuardAssertionToken guardedRwd = new GuardAssertionToken(admin);
        StakingRewards pool = new StakingRewards(address(guardedStk), address(guardedRwd), admin);
        _prepareStake(pool, guardedStk, alice, STAKE);
        vm.prank(admin);
        guardedRwd.approve(address(pool), BUDGET);
        bytes memory guardError = abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);

        uint256 retrySnapshot;
        bytes32 caughtOutcome;
        guardedRwd.configure(pool, true);
        _assertRollback(pool, guardedStk, guardedRwd, admin, abi.encodeCall(StakingRewards.start, (BUDGET)), guardError);
        retrySnapshot = vm.snapshotState();
        guardedRwd.configure(pool, false);
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit CampaignScheduled(admin, BUDGET, T - 1, T - 1 + 7 days, T - 1 + 7 days + 365 days, RATE);
        vm.recordLogs();
        vm.prank(admin);
        pool.start(BUDGET);
        _assertOnlyPoolEvent(pool, keccak256("CampaignScheduled(address,uint256,uint256,uint256,uint256,uint256)"));
        assertEq(guardedRwd.balanceOf(address(pool)), BUDGET);
        assertEq(guardedRwd.balanceOf(admin), SUPPLY - BUDGET);
        assertEq(pool.fundedBudget(), BUDGET);
        assertEq(pool.status(), 1);
        assertEq(pool.enrollmentStart(), T - 1);
        assertEq(pool.rewardStart(), T - 1 + 7 days);
        assertEq(pool.rewardEnd(), T - 1 + 7 days + 365 days);
        assertEq(pool.rewardRate(), RATE);
        assertEq(guardedRwd.allowance(admin, address(pool)), 0);
        caughtOutcome = _snapshot(pool, guardedStk, guardedRwd);
        assertTrue(vm.revertToState(retrySnapshot));
        guardedRwd.configure(StakingRewards(address(0)), false);
        vm.prank(admin);
        pool.start(BUDGET);
        assertEq(_snapshot(pool, guardedStk, guardedRwd), caughtOutcome);

        guardedStk.configure(pool, true);
        _assertRollback(
            pool, guardedStk, guardedRwd, alice, abi.encodeCall(StakingRewards.stake, (STAKE, 0)), guardError
        );
        retrySnapshot = vm.snapshotState();
        guardedStk.configure(pool, false);
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit Staked(alice, STAKE, 0, W_ALICE, T - 1 + 7 days + 30 days);
        vm.recordLogs();
        vm.prank(alice);
        pool.stake(STAKE, 0);
        _assertOnlyPoolEvent(pool, keccak256("Staked(address,uint256,uint8,uint256,uint256)"));
        assertEq(pool.totalPrincipal(), STAKE);
        assertEq(pool.enrollmentWeight(), W_ALICE);
        assertEq(guardedStk.balanceOf(alice), 0);
        assertEq(guardedStk.balanceOf(address(pool)), STAKE);
        assertEq(pool.totalWeight(), W_ALICE);
        assertEq(guardedStk.allowance(alice, address(pool)), 0);
        uint256 unlock = pool.rewardStart() + 30 days;
        bytes32 activePosition = keccak256(abi.encode(true, STAKE, W_ALICE, uint256(11_000), unlock));
        assertEq(_positionHash(pool, alice), activePosition);
        caughtOutcome = _snapshot(pool, guardedStk, guardedRwd);
        assertTrue(vm.revertToState(retrySnapshot));
        guardedStk.configure(StakingRewards(address(0)), false);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        assertEq(_snapshot(pool, guardedStk, guardedRwd), caughtOutcome);

        vm.warp(pool.rewardStart() + 30 days);
        guardedRwd.configure(pool, true);
        _assertRollback(pool, guardedStk, guardedRwd, alice, abi.encodeCall(StakingRewards.claim, ()), guardError);
        retrySnapshot = vm.snapshotState();
        guardedRwd.configure(pool, false);
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit RewardClaimed(alice, 5_184e18);
        vm.recordLogs();
        vm.prank(alice);
        pool.claim();
        _assertOnlyPoolEvent(pool, keccak256("RewardClaimed(address,uint256)"));
        assertEq(pool.totalPaid(), 5_184e18);
        assertEq(guardedRwd.balanceOf(alice), 5_184e18);
        assertEq(guardedRwd.balanceOf(address(pool)), BUDGET - 5_184e18);
        assertEq(pool.earned(alice), 0);
        assertEq(_positionHash(pool, alice), activePosition);
        caughtOutcome = _snapshot(pool, guardedStk, guardedRwd);
        assertTrue(vm.revertToState(retrySnapshot));
        guardedRwd.configure(StakingRewards(address(0)), false);
        vm.prank(alice);
        pool.claim();
        assertEq(_snapshot(pool, guardedStk, guardedRwd), caughtOutcome);

        guardedStk.configure(pool, true);
        _assertRollback(pool, guardedStk, guardedRwd, alice, abi.encodeCall(StakingRewards.withdraw, ()), guardError);
        retrySnapshot = vm.snapshotState();
        guardedStk.configure(pool, false);
        vm.expectEmit(true, false, false, true, address(pool), 1);
        emit Withdrawn(alice, STAKE, W_ALICE);
        vm.recordLogs();
        vm.prank(alice);
        pool.withdraw();
        _assertOnlyPoolEvent(pool, keccak256("Withdrawn(address,uint256,uint256)"));
        assertEq(pool.totalPrincipal(), 0);
        assertEq(pool.totalWeight(), 0);
        assertEq(pool.enrollmentWeight(), W_ALICE);
        assertEq(guardedStk.balanceOf(alice), STAKE);
        assertEq(guardedStk.balanceOf(address(pool)), 0);
        assertEq(pool.earned(alice), 0);
        assertEq(
            _positionHash(pool, alice), keccak256(abi.encode(true, uint256(0), uint256(0), uint256(11_000), unlock))
        );
        caughtOutcome = _snapshot(pool, guardedStk, guardedRwd);
        assertTrue(vm.revertToState(retrySnapshot));
        guardedStk.configure(StakingRewards(address(0)), false);
        vm.prank(alice);
        pool.withdraw();
        assertEq(_snapshot(pool, guardedStk, guardedRwd), caughtOutcome);
    }

    function test_ClaimAndWithdrawalOrderingAtSameTime() public {
        _startAndStakeTwo();
        vm.warp(staking.rewardStart() + 30 days);
        uint256 expected = 1_839_483_870_967_741_935_483;
        uint256 snapshot = vm.snapshotState();
        _claimWithLog(alice, expected);
        _withdrawWithLog(alice, STAKE, W_ALICE);
        assertEq(rwd.balanceOf(alice), expected);
        assertEq(stk.balanceOf(alice), STAKE);
        assertEq(staking.earned(alice), 0);
        _assertAccounting(STAKE, W_BOB, W_ALICE + W_BOB);

        assertTrue(vm.revertToState(snapshot));
        _withdrawWithLog(alice, STAKE, W_ALICE);
        _claimWithLog(alice, expected);
        assertEq(rwd.balanceOf(alice), expected);
        assertEq(stk.balanceOf(alice), STAKE);
        assertEq(staking.earned(alice), 0);
        _assertAccounting(STAKE, W_BOB, W_ALICE + W_BOB);
    }

    function test_LifecyclePermissionsAcrossAllSixActions() public {
        _prepareStake(staking, stk, alice, STAKE);
        _prepareStake(staking, stk, bob, STAKE);
        _rejectAction(admin, abi.encodeCall(StakingRewards.start, (0)), StakingRewards.InvalidBudget.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.stake, (0, 255)), StakingRewards.NotFunded.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.claim, ()), StakingRewards.NotFunded.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.withdraw, ()), StakingRewards.NoPosition.selector);
        _rejectAction(admin, abi.encodeCall(StakingRewards.pause, ()), StakingRewards.NotFunded.selector);
        _rejectAction(admin, abi.encodeCall(StakingRewards.unpause, ()), StakingRewards.NotFunded.selector);

        _fund(staking, rwd, BUDGET);
        _rejectAction(admin, abi.encodeCall(StakingRewards.start, (0)), StakingRewards.AlreadyFunded.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.claim, ()), StakingRewards.NoReward.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.withdraw, ()), StakingRewards.NoPosition.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.pause, ()), StakingRewards.Unauthorized.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.unpause, ()), StakingRewards.Unauthorized.selector);
        uint256 beforeStake = vm.snapshotState();
        vm.prank(admin);
        staking.pause();
        _rejectAction(alice, abi.encodeCall(StakingRewards.stake, (STAKE, 0)), Pausable.EnforcedPause.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.pause, ()), StakingRewards.Unauthorized.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.unpause, ()), StakingRewards.Unauthorized.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.stake, (0, 0)), Pausable.EnforcedPause.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.stake, (STAKE, 255)), Pausable.EnforcedPause.selector);
        assertEq(stk.balanceOf(alice), STAKE);
        assertEq(stk.allowance(alice, address(staking)), STAKE);
        _assertPosition(alice, false, 0, 0, 0, 0);
        assertTrue(staking.paused());
        vm.prank(admin);
        staking.unpause();

        assertTrue(vm.revertToState(beforeStake));
        vm.prank(alice);
        staking.stake(STAKE, 0);
        vm.prank(admin);
        staking.pause();
        _assertPosition(alice, true, STAKE, W_ALICE, 11_000, staking.rewardStart() + 30 days);
        _rejectAction(alice, abi.encodeCall(StakingRewards.withdraw, ()), StakingRewards.StillLocked.selector);
        _rejectAction(admin, abi.encodeCall(StakingRewards.pause, ()), Pausable.EnforcedPause.selector);
        assertTrue(staking.paused());
        vm.prank(admin);
        staking.unpause();
        _rejectAction(admin, abi.encodeCall(StakingRewards.unpause, ()), Pausable.ExpectedPause.selector);
        assertFalse(staking.paused());

        uint256 beforeCutoff = vm.snapshotState();
        for (uint256 pausedCase; pausedCase < 2; ++pausedCase) {
            if (pausedCase == 1) {
                assertTrue(vm.revertToState(beforeCutoff));
                vm.prank(admin);
                staking.pause();
            }
            vm.warp(staking.rewardStart());
            _assertClosedStage(pausedCase == 1);
            _rejectAction(alice, abi.encodeCall(StakingRewards.claim, ()), StakingRewards.NoReward.selector);
            _rejectAction(alice, abi.encodeCall(StakingRewards.withdraw, ()), StakingRewards.StillLocked.selector);
            vm.warp(staking.rewardStart() + 30 days);
            vm.prank(alice);
            staking.claim();
            uint256 atMaturity = staking.earned(alice);
            assertEq(atMaturity, 0);
            uint256 beforeWithdrawal = vm.snapshotState();
            vm.prank(alice);
            staking.withdraw();
            assertEq(stk.balanceOf(alice), STAKE);

            assertTrue(vm.revertToState(beforeWithdrawal));
            vm.warp(staking.rewardEnd());
            _assertClosedStage(pausedCase == 1);
            _rejectAction(bob, abi.encodeCall(StakingRewards.claim, ()), StakingRewards.NoReward.selector);
            _rejectAction(bob, abi.encodeCall(StakingRewards.withdraw, ()), StakingRewards.NoPosition.selector);
            vm.prank(alice);
            staking.withdraw();
            vm.prank(alice);
            staking.claim();
            _rejectAction(alice, abi.encodeCall(StakingRewards.withdraw, ()), StakingRewards.NoPosition.selector);
            _rejectAction(alice, abi.encodeCall(StakingRewards.claim, ()), StakingRewards.NoReward.selector);
            assertEq(rwd.balanceOf(alice), BUDGET);
        }
    }

    function _assertClosedStage(bool wasPaused) private {
        _rejectAction(admin, abi.encodeCall(StakingRewards.start, (0)), StakingRewards.AlreadyFunded.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.start, (0)), StakingRewards.Unauthorized.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.stake, (0, 255)), StakingRewards.EnrollmentClosed.selector);
        _rejectAction(alice, abi.encodeCall(StakingRewards.stake, (0, 255)), StakingRewards.AlreadyStaked.selector);
        _rejectAction(admin, abi.encodeCall(StakingRewards.pause, ()), StakingRewards.EnrollmentClosed.selector);
        _rejectAction(admin, abi.encodeCall(StakingRewards.unpause, ()), StakingRewards.EnrollmentClosed.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.pause, ()), StakingRewards.Unauthorized.selector);
        _rejectAction(bob, abi.encodeCall(StakingRewards.unpause, ()), StakingRewards.Unauthorized.selector);
        assertEq(staking.paused(), wasPaused);
    }

    function _rejectAction(address caller, bytes memory payload, bytes4 reason) private {
        bool beforePause = staking.paused();
        vm.recordLogs();
        vm.prank(caller);
        (bool ok, bytes memory data) = address(staking).call(payload);
        assertFalse(ok);
        assertEq(staking.paused(), beforePause);
        assertEq(data, abi.encodeWithSelector(reason));
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_NormalBudgetThreeEqualParticipantsRoundDownThenRecover() public {
        address carol = makeAddr("carol");
        _fund(staking, rwd, BUDGET);
        _stake(alice, STAKE, 0);
        _stake(bob, STAKE, 0);
        _stake(carol, STAKE, 0);
        vm.warp(staking.rewardStart() + 1);
        assertEq(staking.earned(alice), 666_666_666_666_666);
        assertEq(staking.earned(bob), 666_666_666_666_666);
        assertEq(staking.earned(carol), 666_666_666_666_666);
        uint256 sum = staking.earned(alice) + staking.earned(bob) + staking.earned(carol);
        assertEq(RATE - sum, 2);
        vm.warp(staking.rewardStart() + 3);
        assertEq(staking.earned(alice), 2e15);
        assertEq(staking.earned(bob), 2e15);
        assertEq(staking.earned(carol), 2e15);
        assertEq(staking.earned(alice) + staking.earned(bob) + staking.earned(carol), 6e15);
    }

    function test_ClaimFrequencyPreservesCumulativeRounding() public {
        address carol = makeAddr("carol");
        _fund(staking, rwd, REWARD_DURATION);
        _stake(alice, STAKE, 0);
        _stake(bob, STAKE, 0);
        _stake(carol, STAKE, 0);
        uint256 begin = staking.rewardStart();
        uint256 beforeClaim = vm.snapshotState();
        vm.warp(begin + 4);
        _claimWithLog(alice, 1);
        vm.warp(begin + 6);
        _claimWithLog(alice, 1);
        assertEq(rwd.balanceOf(alice), 2);
        assertEq(staking.totalPaid(), 2);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.earned(bob), 2);
        assertEq(staking.earned(carol), 2);

        assertTrue(vm.revertToState(beforeClaim));
        vm.warp(begin + 6);
        _claimWithLog(alice, 2);
        assertEq(rwd.balanceOf(alice), 2);
        assertEq(staking.totalPaid(), 2);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.earned(bob), 2);
        assertEq(staking.earned(carol), 2);
    }

    function test_TwoMatureWithdrawalsHaveSameOutcomeInBothOrders() public {
        _fund(staking, rwd, BUDGET);
        _stake(alice, STAKE, 0);
        _stake(bob, STAKE, 0);
        vm.warp(staking.rewardStart() + 30 days);
        uint256 beforeWithdraw = vm.snapshotState();
        _withdrawWithLog(alice, STAKE, W_ALICE);
        _withdrawWithLog(bob, STAKE, W_ALICE);
        _assertTwoShortTierWithdrawals();

        assertTrue(vm.revertToState(beforeWithdraw));
        _withdrawWithLog(bob, STAKE, W_ALICE);
        _withdrawWithLog(alice, STAKE, W_ALICE);
        _assertTwoShortTierWithdrawals();
    }

    function _assertTwoShortTierWithdrawals() private view {
        assertEq(stk.balanceOf(alice), STAKE);
        assertEq(stk.balanceOf(bob), STAKE);
        assertEq(stk.balanceOf(address(staking)), 0);
        assertEq(rwd.balanceOf(address(staking)), BUDGET);
        assertEq(rwd.balanceOf(alice), 0);
        assertEq(rwd.balanceOf(bob), 0);
        assertEq(staking.totalPaid(), 0);
        assertEq(staking.earned(alice), 2_592e18);
        assertEq(staking.earned(bob), 2_592e18);
        uint256 unlock = staking.rewardStart() + 30 days;
        _assertPosition(alice, true, 0, 0, 11_000, unlock);
        _assertPosition(bob, true, 0, 0, 11_000, unlock);
        _assertAccounting(0, 0, W_ALICE * 2);
    }

    function _claimWithLog(address account, uint256 amount) private {
        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit RewardClaimed(account, amount);
        vm.recordLogs();
        vm.prank(account);
        staking.claim();
        _assertOnlyPoolEvent(staking, keccak256("RewardClaimed(address,uint256)"));
    }

    function _withdrawWithLog(address account, uint256 amount, uint256 weight) private {
        vm.expectEmit(true, false, false, true, address(staking), 1);
        emit Withdrawn(account, amount, weight);
        vm.recordLogs();
        vm.prank(account);
        staking.withdraw();
        _assertOnlyPoolEvent(staking, keccak256("Withdrawn(address,uint256,uint256)"));
    }

    struct ExpectedPosition {
        address user;
        uint256 amount;
        uint256 multiplier;
        uint256 lockPeriod;
        bool enrolled;
        bool exited;
        uint256 exitTime;
        uint256 paid;
    }

    // T07: build expectations from the scenario, then compare every public read,
    // per-user entitlement, aggregate rounding and both asset ledgers.
    function test_IndependentReferenceLedgerAcrossEveryOperation() public {
        uint256 fundingTime = T;
        uint256 begin = fundingTime + 7 days;
        uint256 end = begin + 365 days;
        ExpectedPosition[3] memory people;
        people[0] = ExpectedPosition(alice, 101e18, 11_000, 30 days, false, false, 0, 0);
        people[1] = ExpectedPosition(bob, 77e18 + 1, 13_000, 90 days, false, false, 0, 0);
        people[2] = ExpectedPosition(makeAddr("carol"), 32e18, 20_000, 365 days, false, false, 0, 0);
        _assertReferenceLedger(people, 0, false, 0, false);
        vm.warp(fundingTime);
        _fund(staking, rwd, BUDGET);
        _assertReferenceLedger(people, fundingTime, false, 0, false);
        vm.prank(admin);
        staking.pause();
        _assertReferenceLedger(people, fundingTime, true, 0, false);
        vm.prank(admin);
        staking.unpause();
        _assertReferenceLedger(people, fundingTime, false, 0, false);
        uint8[3] memory ids = [uint8(0), 1, 3];
        for (uint256 i; i < people.length; ++i) {
            vm.warp(fundingTime + i);
            _stake(people[i].user, people[i].amount, ids[i]);
            people[i].enrolled = true;
            _assertReferenceLedger(people, fundingTime, false, 0, false);
        }
        vm.warp(begin);
        _assertReferenceLedger(people, fundingTime, false, 0, false);
        vm.warp(begin + 1);
        _assertReferenceLedger(people, fundingTime, false, 1, false);
        _referenceClaim(people, 0, 1, begin);
        _assertReferenceLedger(people, fundingTime, false, 1, false);
        vm.warp(begin + 30 days);
        _assertReferenceLedger(people, fundingTime, false, 30 days, false);
        _referenceWithdraw(people, 0);
        _assertReferenceLedger(people, fundingTime, false, 30 days, false);
        _referenceClaim(people, 0, 30 days, begin);
        _assertReferenceLedger(people, fundingTime, false, 30 days, false);
        vm.warp(begin + 91 days);
        _referenceClaim(people, 1, 91 days, begin);
        _assertReferenceLedger(people, fundingTime, false, 91 days, false);
        _referenceWithdraw(people, 1);
        _assertReferenceLedger(people, fundingTime, false, 91 days, false);
        vm.warp(end + 1);
        _assertReferenceLedger(people, fundingTime, false, 365 days, true);
        _referenceWithdraw(people, 2);
        _assertReferenceLedger(people, fundingTime, false, 365 days, true);
        _referenceClaim(people, 2, 365 days, begin);
        _assertReferenceLedger(people, fundingTime, false, 365 days, true);
    }

    function _referenceClaim(ExpectedPosition[3] memory people, uint256 i, uint256 elapsed, uint256 begin) private {
        uint256 allocation = _referenceNumerator(people[i], elapsed, begin) / _registeredWeight(people);
        _claimWithLog(people[i].user, allocation - people[i].paid);
        people[i].paid = allocation;
    }

    function _referenceWithdraw(ExpectedPosition[3] memory people, uint256 i) private {
        _withdrawWithLog(people[i].user, people[i].amount, people[i].amount * people[i].multiplier);
        people[i].exited = true;
        people[i].exitTime = block.timestamp;
    }

    function _registeredWeight(ExpectedPosition[3] memory people) private pure returns (uint256 total) {
        for (uint256 i; i < people.length; ++i) {
            if (people[i].enrolled) total += people[i].amount * people[i].multiplier;
        }
    }

    function _referenceNumerator(ExpectedPosition memory person, uint256 elapsed, uint256 begin)
        private
        pure
        returns (uint256)
    {
        if (!person.enrolled) return 0;
        if (person.exited && person.exitTime < begin + elapsed) elapsed = person.exitTime - begin;
        return elapsed * RATE * person.amount * person.multiplier;
    }

    struct LedgerTotals {
        uint256 originalPrincipal;
        uint256 principal;
        uint256 activeWeight;
        uint256 paid;
        uint256 pending;
        uint256 roundingNumerator;
        uint256 participants;
    }

    function _assertReferenceLedger(
        ExpectedPosition[3] memory people,
        uint256 fundedAt,
        bool expectedPaused,
        uint256 elapsed,
        bool ended
    ) private view {
        uint256 budget = fundedAt == 0 ? 0 : BUDGET;
        uint256 begin = fundedAt == 0 ? 0 : fundedAt + 7 days;
        uint256 end = fundedAt == 0 ? 0 : begin + 365 days;
        uint256 totalRegisteredWeight = _registeredWeight(people);
        assertEq(staking.admin(), admin);
        assertEq(staking.stakingToken(), address(stk));
        assertEq(staking.rewardToken(), address(rwd));
        assertEq(staking.paused(), expectedPaused);
        assertEq(staking.status(), fundedAt == 0 ? 0 : ended ? 3 : block.timestamp < begin ? 1 : 2);
        assertEq(staking.fundedBudget(), budget);
        assertEq(staking.rewardRate(), fundedAt == 0 ? 0 : RATE);
        assertEq(staking.enrollmentStart(), fundedAt);
        assertEq(staking.rewardStart(), begin);
        assertEq(staking.rewardEnd(), end);
        _checkTiers();

        LedgerTotals memory totals;
        for (uint256 i; i < people.length; ++i) {
            ExpectedPosition memory person = people[i];
            if (!person.enrolled) {
                _assertPosition(person.user, false, 0, 0, 0, 0);
                assertEq(staking.earned(person.user), 0);
                assertEq(stk.balanceOf(person.user), 0);
                assertEq(rwd.balanceOf(person.user), 0);
                continue;
            }
            uint256 principal = person.exited ? 0 : person.amount;
            _assertPosition(
                person.user,
                true,
                principal,
                principal * person.multiplier,
                person.multiplier,
                begin + person.lockPeriod
            );
            uint256 theoretical = _referenceNumerator(person, elapsed, begin);
            uint256 allocation = theoretical / totalRegisteredWeight;
            uint256 pending = staking.earned(person.user);
            assertEq(person.paid + pending, allocation);
            assertEq(rwd.balanceOf(person.user), person.paid);
            assertEq(stk.balanceOf(person.user), person.exited ? person.amount : 0);
            totals.originalPrincipal += person.amount;
            totals.principal += principal;
            totals.activeWeight += principal * person.multiplier;
            totals.paid += person.paid;
            totals.pending += pending;
            totals.roundingNumerator += theoretical % totalRegisteredWeight;
            ++totals.participants;
        }
        assertEq(staking.totalPrincipal(), totals.principal);
        assertEq(staking.totalWeight(), totals.activeWeight);
        assertEq(staking.enrollmentWeight(), totalRegisteredWeight);
        assertEq(staking.totalPaid(), totals.paid);
        assertLe(totals.paid + totals.pending, budget);
        assertEq(stk.balanceOf(address(staking)), totals.principal);
        assertEq(stk.balanceOf(admin), SUPPLY - totals.originalPrincipal);
        assertEq(rwd.balanceOf(address(staking)), budget - totals.paid);
        assertEq(rwd.balanceOf(admin), SUPPLY - budget);
        if (totals.participants == 0) assertEq(totals.roundingNumerator, 0);
        else assertLt(totals.roundingNumerator, totals.participants * totalRegisteredWeight);
    }

    function test_ClaimMakesNoCallToStkIncludingBalanceReads() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(token), address(rwd), admin);
        _fund(pool, rwd, BUDGET);
        _prepareStake(pool, token, alice, STAKE);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        vm.warp(pool.rewardStart() + 1);
        token.setModes(FaultToken.Mode.RevertTransfer, FaultToken.Mode.RevertTransfer);
        token.setRejectBalanceReads(true);
        vm.expectRevert(FaultToken.DeliberateFailure.selector);
        token.balanceOf(address(pool));
        vm.expectCall(address(token), bytes(""), uint64(0));
        vm.prank(alice);
        pool.claim();
        assertEq(rwd.balanceOf(alice), RATE);
        assertEq(pool.totalPaid(), RATE);
    }

    function test_WithdrawMakesNoCallToRwdIncludingBalanceReads() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(stk), address(token), admin);
        _fund(pool, token, BUDGET);
        _prepareStake(pool, stk, alice, STAKE);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        vm.warp(pool.rewardStart() + 30 days);
        token.setModes(FaultToken.Mode.RevertTransfer, FaultToken.Mode.RevertTransfer);
        token.setRejectBalanceReads(true);
        vm.expectRevert(FaultToken.DeliberateFailure.selector);
        token.balanceOf(address(pool));
        vm.expectCall(address(token), bytes(""), uint64(0));
        vm.prank(alice);
        pool.withdraw();
        assertEq(stk.balanceOf(alice), STAKE);
        assertEq(pool.earned(alice), 5_184e18);
    }

    function test_OutgoingTokenMovementAndAccountingRollBackOnFalseReturn() public {
        FaultToken faultStk = new FaultToken(admin);
        FaultToken faultRwd = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(faultStk), address(faultRwd), admin);
        _fund(pool, faultRwd, BUDGET);
        _prepareStake(pool, faultStk, alice, STAKE);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        vm.warp(pool.rewardStart() + 30 days);
        faultRwd.setModes(FaultToken.Mode.Normal, FaultToken.Mode.MoveThenFalse);
        faultStk.setModes(FaultToken.Mode.Normal, FaultToken.Mode.MoveThenFalse);
        _assertRollback(
            pool,
            faultStk,
            faultRwd,
            alice,
            abi.encodeCall(StakingRewards.claim, ()),
            abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(faultRwd))
        );
        _assertRollback(
            pool,
            faultStk,
            faultRwd,
            alice,
            abi.encodeCall(StakingRewards.withdraw, ()),
            abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(faultStk))
        );
        faultStk.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        faultRwd.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        vm.startPrank(alice);
        pool.withdraw();
        pool.claim();
        vm.stopPrank();
        assertEq(faultStk.balanceOf(alice), STAKE);
        assertEq(faultRwd.balanceOf(alice), 5_184e18);
    }

    function _assertRollback(
        StakingRewards pool,
        ERC20 stakeAsset,
        ERC20 rewardAsset,
        address caller,
        bytes memory payload,
        bytes memory expectedError
    ) private {
        bytes32 beforeOperation = _snapshot(pool, stakeAsset, rewardAsset);
        vm.recordLogs();
        vm.prank(caller);
        (bool ok, bytes memory errorData) = address(pool).call(payload);
        assertFalse(ok);
        assertEq(errorData, expectedError);
        assertEq(_snapshot(pool, stakeAsset, rewardAsset), beforeOperation);
        // A token mock may record an attempted Transfer before it returns false.
        // The full token state must roll back and no pool success event may be attempted.
        Vm.Log[] memory entries = vm.getRecordedLogs();
        for (uint256 i; i < entries.length; ++i) {
            assertNotEq(entries[i].emitter, address(pool));
        }
    }

    function _snapshot(StakingRewards pool, ERC20 stakeAsset, ERC20 rewardAsset) private view returns (bytes32) {
        bytes32 schedule = keccak256(
            abi.encode(
                pool.fundedBudget(),
                pool.rewardRate(),
                pool.enrollmentStart(),
                pool.rewardStart(),
                pool.rewardEnd(),
                pool.status(),
                pool.paused(),
                pool.admin(),
                pool.stakingToken(),
                pool.rewardToken()
            )
        );
        bytes32 accounting = keccak256(
            abi.encode(
                pool.totalPrincipal(),
                pool.totalWeight(),
                pool.enrollmentWeight(),
                pool.totalPaid(),
                _positionSnapshot(pool, alice),
                _positionSnapshot(pool, bob),
                _positionSnapshot(pool, admin)
            )
        );
        return keccak256(
            abi.encode(
                schedule,
                accounting,
                _tokenSnapshot(stakeAsset, address(pool)),
                _tokenSnapshot(rewardAsset, address(pool))
            )
        );
    }

    function _positionSnapshot(StakingRewards pool, address account) private view returns (bytes32) {
        return keccak256(abi.encode(_positionHash(pool, account), pool.earned(account)));
    }

    function _positionHash(StakingRewards pool, address account) private view returns (bytes32) {
        (bool registered, uint256 principal, uint256 weight, uint256 multiplier, uint256 unlock) =
            pool.positionOf(account);
        return keccak256(abi.encode(registered, principal, weight, multiplier, unlock));
    }

    function _tokenSnapshot(ERC20 token, address pool) private view returns (bytes32) {
        return keccak256(
            abi.encode(
                token.totalSupply(),
                token.balanceOf(pool),
                token.balanceOf(admin),
                token.balanceOf(alice),
                token.balanceOf(bob),
                token.allowance(admin, pool),
                token.allowance(alice, pool),
                token.allowance(bob, pool)
            )
        );
    }

    function _assertOnlyPoolEvent(StakingRewards pool, bytes32 signature) private view {
        Vm.Log[] memory entries = vm.getRecordedLogs();
        uint256 count;
        for (uint256 i; i < entries.length; ++i) {
            if (entries[i].emitter != address(pool)) continue;
            ++count;
            assertEq(entries[i].topics.length, 2);
            assertEq(entries[i].topics[0], signature);
        }
        assertEq(count, 1);
    }

    function _assertPosition(
        address user,
        bool registered,
        uint256 principal,
        uint256 weight,
        uint256 multiplier,
        uint256 unlock
    ) private view {
        (bool h, uint256 p, uint256 w, uint256 m, uint256 u) = staking.positionOf(user);
        assertEq(h, registered);
        assertEq(p, principal);
        assertEq(w, weight);
        assertEq(m, multiplier);
        assertEq(u, unlock);
    }

    function _assertClosedForFreshStake() private {
        vm.expectRevert(StakingRewards.EnrollmentClosed.selector);
        vm.prank(bob);
        staking.stake(STAKE, 0);
    }

    function _assertPauseLog(StakingRewards pool, string memory signature, address account) private view {
        Vm.Log[] memory entries = vm.getRecordedLogs();
        assertEq(entries.length, 1);
        assertEq(entries[0].emitter, address(pool));
        assertEq(entries[0].topics.length, 1);
        assertEq(entries[0].topics[0], keccak256(bytes(signature)));
        assertEq(entries[0].data, abi.encode(account));
    }

    function _assertAccounting(uint256 principal, uint256 activeWeight, uint256 originalWeight) private view {
        (, uint256 alicePrincipal, uint256 aliceWeight,,) = staking.positionOf(alice);
        (, uint256 bobPrincipal, uint256 bobWeight,,) = staking.positionOf(bob);
        assertEq(staking.totalPrincipal(), principal);
        assertEq(staking.totalPrincipal(), alicePrincipal + bobPrincipal);
        assertEq(staking.totalWeight(), activeWeight);
        assertEq(staking.totalWeight(), aliceWeight + bobWeight);
        assertEq(staking.enrollmentWeight(), originalWeight);
        assertGe(stk.balanceOf(address(staking)), principal);
        assertLe(staking.totalPaid() + staking.earned(alice) + staking.earned(bob), staking.fundedBudget());
        assertGe(rwd.balanceOf(address(staking)), staking.fundedBudget() - staking.totalPaid());
    }

    function test_Claim_TwoUsers() public {
        _startAndStakeTwo();
        vm.warp(staking.rewardStart() + 15_500);
        _claimWithLog(alice, 11e18);
        assertEq(staking.totalPaid(), 11e18);
        assertEq(rwd.balanceOf(alice), 11e18);
        assertEq(staking.earned(alice), 0);
        assertEq(rwd.balanceOf(bob), 0);
        assertEq(staking.earned(bob), 20e18);
        _claimWithLog(bob, 20e18);
        assertEq(rwd.balanceOf(bob), 20e18);
        assertEq(staking.earned(bob), 0);
        assertEq(staking.totalPaid(), 31e18);
        _assertAccounting(2 * STAKE, W_ALICE + W_BOB, W_ALICE + W_BOB);
    }

    function test_Start_RejectDecreasingReceipt() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(stk), address(token), admin);
        vm.startPrank(admin);
        token.transfer(address(pool), 1);
        token.approve(address(pool), BUDGET);
        vm.stopPrank();
        token.setModes(FaultToken.Mode.DecreasingReceipt, FaultToken.Mode.Normal);
        _assertRollback(
            pool,
            stk,
            token,
            admin,
            abi.encodeCall(StakingRewards.start, (BUDGET)),
            abi.encodeWithSelector(StakingRewards.ReceiptMismatch.selector)
        );
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        vm.prank(admin);
        pool.start(BUDGET);
        assertEq(pool.fundedBudget(), BUDGET);
        assertEq(token.balanceOf(address(pool)), BUDGET + 1);
    }

    function test_Stake_RejectDecreasingReceipt() public {
        FaultToken token = new FaultToken(admin);
        StakingRewards pool = new StakingRewards(address(token), address(rwd), admin);
        _fund(pool, rwd, BUDGET);
        vm.prank(admin);
        token.transfer(address(pool), 1);
        _prepareStake(pool, token, alice, STAKE);
        token.setModes(FaultToken.Mode.DecreasingReceipt, FaultToken.Mode.Normal);
        _assertRollback(
            pool,
            token,
            rwd,
            alice,
            abi.encodeCall(StakingRewards.stake, (STAKE, 0)),
            abi.encodeWithSelector(StakingRewards.ReceiptMismatch.selector)
        );
        token.setModes(FaultToken.Mode.Normal, FaultToken.Mode.Normal);
        vm.prank(alice);
        pool.stake(STAKE, 0);
        assertEq(pool.totalPrincipal(), STAKE);
        assertEq(token.balanceOf(address(pool)), STAKE + 1);
    }
}
