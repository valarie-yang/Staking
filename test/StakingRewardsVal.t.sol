// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "../src/StakingRewards.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

contract ValFixedSupplyToken is ERC20 {
    constructor(string memory name_, string memory symbol_, address recipient) ERC20(name_, symbol_) {
        _mint(recipient, 1_000_000 * 1e18);
    }
}

contract StakingRewardsValTest is Test {
    ValFixedSupplyToken private stk;
    ValFixedSupplyToken private rwd;
    StakingRewards private staking;

    address private admin = address(1);
    address private alice = address(2);
    address private bob = address(3);
    address private charlie = address(4);

    uint256 private constant BUDGET = 63_072 * 1e18;
    uint256 private constant AMOUNT = 100 * 1e18;

    function setUp() public {
        stk = new ValFixedSupplyToken("Staking Token", "STK", admin);
        rwd = new ValFixedSupplyToken("Reward Token", "RWD", admin);
        staking = new StakingRewards(address(stk), address(rwd), admin);
    }

    function test_InitialStatus() public view {
        assertEq(staking.status(), 0);
    }

    function test_InitialPaused() public view {
        assertFalse(staking.paused());
    }

    function test_InitialBudget() public view {
        assertEq(staking.fundedBudget(), 0);
    }

    function test_Constructor_RejectZeroAdmin() public {
        vm.expectRevert(StakingRewards.InvalidConfiguration.selector);
        new StakingRewards(address(stk), address(rwd), address(0));
    }

    function test_Constructor_RejectSameToken() public {
        vm.expectRevert(StakingRewards.InvalidConfiguration.selector);
        new StakingRewards(address(stk), address(stk), admin);
    }

    function test_Start_RejectZeroBudget() public {
        vm.prank(admin);
        vm.expectRevert(StakingRewards.InvalidBudget.selector);
        staking.start(0);
    }

    function test_start_Success() public {
        _start();

        assertEq(staking.fundedBudget(), BUDGET);
        assertEq(staking.status(), 1);
        assertEq(staking.rewardRate(), BUDGET / 365 days);
    }

    function test_stake_Success() public {
        _start();
        _stake(alice, 0);

        (bool hasStaked, uint256 principal, uint256 weight,,) = staking.positionOf(alice);
        assertTrue(hasStaked);
        assertEq(principal, AMOUNT);
        assertEq(weight, AMOUNT * 11_000);
    }

    function test_Earned_TwoUsersDifferentTiers() public {
        _start();

        _stake(alice, 0);
        _stake(bob, 3);

        vm.warp(staking.rewardStart() + 15_500);

        assertEq(staking.earned(alice), 11e18);
        assertEq(staking.earned(bob), 20e18);
    }

    function test_Withdraw_RevertBeforeUnlock() public {
        _start();
        _stake(alice, 0);

        uint256 unlockTime = staking.rewardStart() + 30 days;
        vm.warp(unlockTime - 1);

        vm.prank(alice);
        vm.expectRevert(StakingRewards.StillLocked.selector);
        staking.withdraw();

        (, uint256 principal,,,) = staking.positionOf(alice);
        assertEq(principal, AMOUNT);
        assertEq(stk.balanceOf(alice), 0);

        assertEq(staking.totalPrincipal(), AMOUNT);
        assertEq(staking.totalWeight(), AMOUNT * 11_000);
        assertEq(staking.enrollmentWeight(), AMOUNT * 11_000);
    }

    function test_Withdraw_SuccessAtUnlock() public {
        _start();
        _stake(alice, 0);

        uint256 unlockTime = staking.rewardStart() + 30 days;
        vm.warp(unlockTime);
        vm.prank(alice);
        staking.withdraw();

        (, uint256 principal,,,) = staking.positionOf(alice);
        assertEq(principal, 0);
        assertEq(stk.balanceOf(alice), AMOUNT);

        assertEq(staking.totalPrincipal(), 0);
        assertEq(staking.totalWeight(), 0);
        assertEq(staking.enrollmentWeight(), AMOUNT * 11_000);
    }

    function test_Pause_BlockStake() public {
        _start();
        _prepare(bob, AMOUNT);

        vm.prank(admin);
        staking.pause();

        assertTrue(staking.paused());

        vm.prank(bob);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        staking.stake(AMOUNT, 0);
    }

    function test_Start_RejectAlreadyFunded() public {
        _start();

        vm.prank(admin);
        vm.expectRevert(StakingRewards.AlreadyFunded.selector);
        staking.start(BUDGET);
    }

    function test_Stake_RejectZeroAmount() public {
        _start();
        _prepare(alice, AMOUNT);

        vm.prank(alice);
        vm.expectRevert(StakingRewards.InvalidAmount.selector);
        staking.stake(0, 0);

        (bool hasStaked, uint256 principal,,,) = staking.positionOf(alice);

        assertFalse(hasStaked);
        assertEq(principal, 0);
        assertEq(stk.balanceOf(alice), AMOUNT);
    }

    function test_Stake_RejectAlreadyStaked() public {
        _start();
        _stake(alice, 0);

        vm.prank(alice);
        vm.expectRevert(StakingRewards.AlreadyStaked.selector);
        staking.stake(AMOUNT, 0);

        assertEq(staking.totalPrincipal(), AMOUNT);
    }

    function test_Stake_RejectInvalidTier() public {
        _start();
        _prepare(alice, AMOUNT);

        vm.prank(alice);
        vm.expectRevert(StakingRewards.InvalidTier.selector);
        staking.stake(AMOUNT, 4);

        vm.prank(alice);
        vm.expectRevert(StakingRewards.InvalidTier.selector);
        staking.stake(AMOUNT, 255);
    }

    function test_Withdraw_RejectNoPosition() public {
        _start();

        vm.prank(alice);
        vm.expectRevert(StakingRewards.NoPosition.selector);
        staking.withdraw();
    }

    function test_Claim_RejectNotFunded() public {
        vm.prank(alice);
        vm.expectRevert(StakingRewards.NotFunded.selector);
        staking.claim();
    }

    function test_Claim_RejectNoReward() public {
        _start();
        _stake(alice, 0);

        vm.warp(staking.rewardStart());

        vm.prank(alice);
        vm.expectRevert(StakingRewards.NoReward.selector);
        staking.claim();
    }

    function test_Claim_Success() public {
        _start();
        _stake(alice, 0);
        _stake(bob, 3);

        vm.warp(staking.rewardStart() + 15_500);

        vm.prank(alice);
        staking.claim();

        assertEq(staking.totalPaid(), 11e18);
        assertEq(rwd.balanceOf(alice), 11e18);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.totalPrincipal(), AMOUNT * 2);

        assertEq(staking.earned(bob), 20e18);
        assertEq(rwd.balanceOf(bob), 0);
    }

    function test_Claim_RejectDoubleClaim() public {
        _start();
        _stake(alice, 0);

        vm.warp(staking.rewardStart() + 500);

        vm.prank(alice);
        staking.claim();
        assertEq(rwd.balanceOf(alice), 1e18);

        vm.prank(alice);
        vm.expectRevert(StakingRewards.NoReward.selector);
        staking.claim();
        assertEq(rwd.balanceOf(alice), 1e18);
        assertEq(staking.totalPaid(), 1e18);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.totalPrincipal(), AMOUNT);
    }

    function test_Claim_TwoUsers() public {
        _start();
        _stake(alice, 0);
        _stake(bob, 3);

        vm.warp(staking.rewardStart() + 15_500);

        vm.prank(alice);
        staking.claim();

        assertEq(rwd.balanceOf(alice), 11e18);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.totalPaid(), 11e18);

        assertEq(rwd.balanceOf(bob), 0);
        assertEq(staking.earned(bob), 20e18);

        vm.prank(bob);
        staking.claim();

        assertEq(rwd.balanceOf(bob), 20e18);
        assertEq(staking.earned(bob), 0);
        assertEq(staking.totalPaid(), 31e18);

        assertEq(staking.totalPrincipal(), AMOUNT * 2);
    }

    function test_Unpause_AllowStake() public {
        _start();
        _prepare(alice, AMOUNT);

        vm.prank(admin);
        staking.pause();

        assertTrue(staking.paused());

        vm.prank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        staking.stake(AMOUNT, 0);
        assertEq(stk.balanceOf(alice), AMOUNT);
        assertEq(stk.allowance(alice, address(staking)), AMOUNT);

        vm.prank(admin);
        staking.unpause();

        vm.prank(alice);
        staking.stake(AMOUNT, 0);
        assertEq(staking.totalPrincipal(), AMOUNT);
    }

    function test_Pause_RejectUnauthorized() public {
        _start();

        vm.prank(alice);
        vm.expectRevert(StakingRewards.Unauthorized.selector);
        staking.pause();

        assertFalse(staking.paused());
    }

    function test_Pause_RejectAlreadyPaused() public {
        _start();

        vm.prank(admin);
        staking.pause();
        assertTrue(staking.paused());

        vm.prank(admin);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        staking.pause();

        assertTrue(staking.paused());
    }

    function test_Unpause_RejectNotPaused() public {
        _start();

        assertFalse(staking.paused());

        vm.prank(admin);
        vm.expectRevert(Pausable.ExpectedPause.selector);
        staking.unpause();

        assertFalse(staking.paused());
    }

    function test_Claim_EmitRewardClaimed() public {
        _start();
        _stake(alice, 0);

        vm.warp(staking.rewardStart() + 500);

        vm.expectEmit(true, false, false, true, address(staking));
        emit StakingRewards.RewardClaimed(alice, 1e18);

        vm.prank(alice);
        staking.claim();

        assertEq(rwd.balanceOf(alice), 1e18);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.totalPaid(), 1e18);
    }

    function test_Pause_EmitPaused() public {
        _start();
        vm.expectEmit(false, false, false, true, address(staking));
        emit Pausable.Paused(admin);

        vm.prank(admin);
        staking.pause();

        assertTrue(staking.paused());
    }

    function test_Stake_EmitStaked() public {
        _start();
        _prepare(alice, AMOUNT);

        uint256 unlockTime = staking.rewardStart() + 30 days;

        vm.expectEmit(true, false, false, true, address(staking));
        emit StakingRewards.Staked(alice, AMOUNT, 0, AMOUNT * 11_000, unlockTime);

        vm.prank(alice);
        staking.stake(AMOUNT, 0);
        (,, uint256 weight,,) = staking.positionOf(alice);
        assertEq(weight, AMOUNT * 11_000);
        assertEq(staking.totalPrincipal(), AMOUNT);
    }

    function test_Withdraw_EmitWithdrawn() public {
        _start();
        _stake(alice, 0);

        uint256 weight = AMOUNT * 11_000;
        assertEq(staking.enrollmentWeight(), weight);

        vm.warp(staking.rewardStart() + 30 days);

        vm.expectEmit(true, false, false, true, address(staking));
        emit StakingRewards.Withdrawn(alice, AMOUNT, weight);

        vm.prank(alice);
        staking.withdraw();

        assertEq(stk.balanceOf(alice), AMOUNT);
        assertEq(staking.totalPrincipal(), 0);
        assertEq(staking.totalWeight(), 0);
        assertEq(staking.enrollmentWeight(), weight);
    }

    function test_Stake_MinimumAmount() public {
        _start();
        _prepare(alice, AMOUNT);
        _prepare(bob, AMOUNT);
        _prepare(charlie, AMOUNT);

        vm.prank(alice);
        vm.expectRevert(StakingRewards.InvalidAmount.selector);
        staking.stake(1e18 - 1, 0);

        (bool joined,,,,) = staking.positionOf(alice);
        assertFalse(joined);
        assertEq(stk.balanceOf(alice), AMOUNT);
        assertEq(stk.allowance(alice, address(staking)), AMOUNT);

        vm.prank(bob);
        staking.stake(1e18, 0);
        (, uint256 b,,,) = staking.positionOf(bob);

        vm.prank(charlie);
        staking.stake(1e18 + 1, 0);
        (, uint256 c,,,) = staking.positionOf(charlie);

        assertEq(b, 1e18);
        assertEq(c, 1e18 + 1);

        assertEq(stk.balanceOf(bob), AMOUNT - 1e18);
        assertEq(stk.balanceOf(charlie), AMOUNT - 1e18 - 1);

        assertEq(staking.totalPrincipal(), 2e18 + 1);
        assertEq(stk.balanceOf(address(staking)), 2e18 + 1);
    }

    function test_Stake_EnrollmentBoundary() public {
        _start();
        _prepare(bob, AMOUNT);
        _prepare(charlie, AMOUNT);

        vm.warp(staking.rewardStart() - 1);
        _stake(alice, 0);
        assertEq(staking.status(), 1);

        (,,,, uint256 unlock) = staking.positionOf(alice);
        assertEq(unlock, staking.rewardStart() + 30 days);
        assertEq(staking.earned(alice), 0);

        vm.warp(staking.rewardStart());

        assertEq(staking.status(), 2);
        assertEq(staking.earned(alice), 0);

        vm.prank(bob);
        vm.expectRevert(StakingRewards.EnrollmentClosed.selector);
        staking.stake(AMOUNT, 0);

        vm.warp(staking.rewardStart() + 1);

        vm.prank(charlie);
        vm.expectRevert(StakingRewards.EnrollmentClosed.selector);
        staking.stake(AMOUNT, 0);

        assertEq(staking.earned(alice), 2e15);
        assertEq(staking.earned(charlie), 0);
        assertEq(stk.balanceOf(bob), AMOUNT);
        assertEq(stk.balanceOf(charlie), AMOUNT);
        assertEq(staking.totalPrincipal(), AMOUNT);
    }

    function test_Earned_StopAtRewardEnd() public {
        _start();
        _stake(alice, 3);

        vm.warp(staking.rewardEnd() - 1);
        assertEq(staking.status(), 2);
        assertEq(staking.earned(alice), BUDGET - 2e15);

        vm.warp(staking.rewardEnd());
        assertEq(staking.earned(alice), BUDGET);
        assertEq(staking.status(), 3);

        vm.warp(staking.rewardEnd() + 1);
        assertEq(staking.earned(alice), BUDGET);

        vm.warp(staking.rewardEnd() + 30 days);
        assertEq(staking.earned(alice), BUDGET);
        assertEq(rwd.balanceOf(alice), 0);

        vm.prank(alice);
        staking.claim();

        assertEq(rwd.balanceOf(alice), BUDGET);
        assertEq(staking.totalPaid(), BUDGET);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.totalPrincipal(), AMOUNT);
    }

    function test_Withdraw_FreezeReward() public {
        _start();
        _stake(alice, 0);
        _stake(bob, 3);

        uint256 unlock = staking.rewardStart() + 30 days;
        uint256 registered = AMOUNT * 31_000;

        assertEq(staking.totalPrincipal(), 2 * AMOUNT);
        assertEq(staking.totalWeight(), registered);
        assertEq(staking.enrollmentWeight(), registered);

        vm.warp(unlock);
        uint256 emitted = 5_184e18;
        uint256 aliceReward = emitted * 11 / 31;
        uint256 bobReward = emitted * 20 / 31;

        assertEq(staking.earned(alice), aliceReward);
        assertEq(staking.earned(bob), bobReward);

        vm.prank(alice);
        staking.withdraw();
        (, uint256 principal, uint256 weight,,) = staking.positionOf(alice);
        assertEq(principal, 0);
        assertEq(weight, 0);

        assertEq(stk.balanceOf(alice), AMOUNT);
        assertEq(rwd.balanceOf(alice), 0);

        assertEq(staking.earned(alice), aliceReward);
        assertEq(staking.totalPrincipal(), AMOUNT);
        assertEq(staking.totalWeight(), AMOUNT * 20_000);
        assertEq(staking.enrollmentWeight(), registered);
        assertEq(staking.totalPaid(), 0);

        vm.warp(unlock + 15_500);
        assertEq(staking.earned(alice), aliceReward);
        assertEq(staking.earned(bob), bobReward + 20e18);

        vm.prank(alice);
        staking.claim();

        assertEq(rwd.balanceOf(alice), aliceReward);
        assertEq(staking.earned(alice), 0);
        assertEq(staking.totalPaid(), aliceReward);
        assertEq(staking.earned(bob), bobReward + 20e18);
    }

    function test_Earned_RoundingDown() public {
        _start();
        _stake(alice, 0);
        _stake(bob, 0);
        _stake(charlie, 0);

        uint256 start = staking.rewardStart();

        vm.warp(start + 1);
        assertEq(staking.earned(alice), 666_666_666_666_666);
        assertEq(staking.earned(bob), 666_666_666_666_666);
        assertEq(staking.earned(charlie), 666_666_666_666_666);

        uint256 sum = staking.earned(alice) + staking.earned(bob) + staking.earned(charlie);

        assertEq(staking.rewardRate() - sum, 2);

        vm.warp(start + 3);
        assertEq(staking.earned(alice), 2e15);
        assertEq(staking.earned(bob), 2e15);
        assertEq(staking.earned(charlie), 2e15);
        assertEq(staking.earned(alice) + staking.earned(bob) + staking.earned(charlie), 6e15);
    }

    function _start() internal {
        vm.startPrank(admin);
        rwd.approve(address(staking), BUDGET);
        staking.start(BUDGET);
        vm.stopPrank();
    }

    function _prepare(address user, uint256 amount) internal {
        vm.prank(admin);
        stk.transfer(user, amount);

        vm.prank(user);
        stk.approve(address(staking), amount);
    }

    function _stake(address user, uint8 tier) internal {
        _prepare(user, AMOUNT);

        vm.prank(user);
        staking.stake(AMOUNT, tier);
    }
}
