// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FixedSupplyToken} from "./StakingRewards.t.sol";
import {StakingRewards} from "../src/StakingRewards.sol";

contract StakingRewardsFlowTest is Test {
    function test_WithdrawPrincipalThenClaimFrozenReward() public {
        // 管理员准备奖励。Alice 持有本金，两种代币分别授权。
        address alice = makeAddr("alice");
        FixedSupplyToken stk = new FixedSupplyToken("Stake", "STK", alice);
        FixedSupplyToken rwd = new FixedSupplyToken("Reward", "RWD", address(this));
        StakingRewards pool = new StakingRewards(address(stk), address(rwd), address(this));
        uint256 budget = 365 days * 0.002 ether;
        rwd.approve(address(pool), budget);
        pool.start(budget);

        vm.startPrank(alice);
        uint256 initialStk = stk.balanceOf(alice);
        stk.approve(address(pool), 100 ether);
        pool.stake(100 ether, 0);
        assertEq(pool.earned(alice), 0);

        // Alice 是唯一参与者，30 天应得 5,184 RWD。
        vm.warp(pool.rewardStart() + 30 days);
        uint256 expectedReward = 5_184 ether;
        assertEq(pool.earned(alice), expectedReward);
        pool.withdraw();
        assertEq(stk.balanceOf(alice), initialStk);
        assertEq(rwd.balanceOf(alice), 0);
        assertEq(pool.totalWeight(), 0);

        // 等到活动结束再领取，奖励仍停在提现当天。
        vm.warp(pool.rewardEnd());
        assertEq(pool.earned(alice), expectedReward);
        pool.claim();
        assertEq(rwd.balanceOf(alice), expectedReward);
        assertEq(pool.totalPaid(), expectedReward);
        assertEq(pool.earned(alice), 0);
        vm.stopPrank();
    }
}
