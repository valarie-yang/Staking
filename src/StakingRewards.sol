// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";

/**
 * @title Staking Rewards
 * @author Valarie Yang
 * @notice 
 */
interface IStakingRewards {
    struct Position {
        bool hasStaked;
        uint256 principal;
        uint256 weight;
        uint256 multiplierBps;
        uint256 unlockTime;
        uint256 claimedReward;
        uint256 frozenReward;
    }
    // State-changing operations (6)
    function start(uint256 budgetWei) external;
    function stake(uint256 amount, uint8 tier) external;
    function claim() external;
    function withdraw() external;
    function pause() external;
    function unpause() external;
    function paused() external view returns (bool);

    // Explicit read functions (4)
    function status() external view returns (uint8);
    function tierConfig(uint8 tier)
        external pure returns (uint256 lockDuration, uint256 multiplierBps);
    function earned(address user) external view returns (uint256);
    function positionOf(address user) external view returns (
        bool hasStaked,
        uint256 principal,
        uint256 weight,
        uint256 multiplierBps,
        uint256 unlockTime
    );

    // Global state getters (12)
    function totalPrincipal() external view returns (uint256);
    function totalWeight() external view returns (uint256);
    function enrollmentWeight() external view returns (uint256);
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

contract StakingRewards is ReentrancyGuard, Pausable, IStakingRewards {
    using SafeERC20 for IERC20;
    enum stakingState{Unfunded, EnrollmentOpen, RewardActive, Ended}

    uint256 private constant REWARD_DURATION = 31_536_000;
    uint256 private constant TOTAL_SUPPLY = 1_000_000 * 1e18;
    uint256 private constant ENROLLMENT_DURATION = 7 days;
    uint256 private constant MILESTONE_0_DURATION = 30 days;
    uint256 private constant MILESTONE_1_DURATION = 90 days;
    uint256 private constant MILESTONE_2_DURATION = 180 days;
    uint256 private constant MILESTONE_3_DURATION = 365 days;
    uint256 private constant MILESTONE_0_REWARD = 11_000;
    uint256 private constant MILESTONE_1_REWARD = 13_000;
    uint256 private constant MILESTONE_2_REWARD = 15_000;
    uint256 private constant MILESTONE_3_REWARD = 20_000;

    IERC20 private immutable _stakingToken;
    IERC20 private immutable _rewardToken;
    uint256 public fundedBudget;
    uint256 public rewardRate;
    uint256 public enrollmentStart;
    uint256 public rewardStart;
    uint256 public rewardEnd;
    address public immutable admin;
    uint256 public totalPrincipal;
    uint256 public totalWeight;
    uint256 public enrollmentWeight;
    uint256 public totalPaid;

    mapping(address => Position) private _positions;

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
        
    event Withdrawn(
        address indexed user,
        uint256 amount,
        uint256 weight
        );
        
    event RewardClaimed(address indexed user, uint256 amount);

    //start
    error InvalidConfiguration();
    error Unauthorized();
    error AlreadyFunded();
    error InvalidBudget();
    error ReceiptMismatch();
    error NotFunded();
    error AlreadyStaked();
    error EnrollmentClosed();
    error InvalidAmount();
    error InvalidTier();
    error NoReward();
    error NoPosition();
    error StillLocked();

    modifier onlyAdmin() {
        if(msg.sender != admin) revert Unauthorized();
        _;
    }

    constructor (address stk, address rwd, address admin_) {
        if(stk == rwd || admin_ == address(0) || stk.code.length == 0 || rwd .code.length == 0) revert InvalidConfiguration(); 
        if(IERC20Metadata(stk).decimals() != 18 || IERC20(stk).totalSupply() != TOTAL_SUPPLY) revert InvalidConfiguration();
        if(IERC20Metadata(rwd).decimals() != 18 || IERC20(rwd).totalSupply() != TOTAL_SUPPLY) revert InvalidConfiguration();

        _stakingToken = IERC20(stk);
        _rewardToken = IERC20(rwd);
        admin = admin_;
    }

    function start(uint256 budgetWei) external nonReentrant onlyAdmin{
        if(fundedBudget != 0) revert AlreadyFunded();
        if(budgetWei == 0 || budgetWei > TOTAL_SUPPLY || budgetWei % REWARD_DURATION != 0) revert InvalidBudget();

        uint256 balanceBefore = _rewardToken.balanceOf(address(this));
        _rewardToken.safeTransferFrom(msg.sender, address(this), budgetWei);
        uint256 balanceAfter = _rewardToken.balanceOf(address(this));
        if(balanceAfter < balanceBefore) revert ReceiptMismatch();
        if(balanceAfter - balanceBefore != budgetWei) revert ReceiptMismatch();

        fundedBudget = budgetWei;
        enrollmentStart = block.timestamp;
        rewardStart = enrollmentStart + ENROLLMENT_DURATION;
        rewardEnd = rewardStart + REWARD_DURATION;
        rewardRate = budgetWei / REWARD_DURATION;

        emit CampaignScheduled(msg.sender, budgetWei, enrollmentStart, rewardStart, rewardEnd, rewardRate);
    }

    function stake(uint256 amount, uint8 tier) external nonReentrant {
        if(fundedBudget == 0) revert NotFunded();
        if(_positions[msg.sender].hasStaked) revert AlreadyStaked();
        if(block.timestamp >= rewardStart) revert EnrollmentClosed();
        _requireNotPaused();
        if(amount < 1e18) revert InvalidAmount();

        (uint256 lockDuration, uint256 multiplierBps) = tierConfig(tier);

        uint256 balanceBefore = _stakingToken.balanceOf(address(this));
        _stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        uint256 balanceAfter = _stakingToken.balanceOf(address(this));
        if (balanceAfter < balanceBefore) revert ReceiptMismatch();
        uint256 stakingAmount = balanceAfter - balanceBefore;
        if(stakingAmount != amount) revert ReceiptMismatch();
        
        uint256 stakingWeight = stakingAmount * multiplierBps;
        uint256 unlockTime = rewardStart + lockDuration;
        
        _positions[msg.sender] = Position({
            hasStaked: true,
            principal: stakingAmount,
            weight: stakingWeight,
            multiplierBps: multiplierBps,
            unlockTime: unlockTime,
            claimedReward: 0,
            frozenReward: 0
        });

        totalPrincipal += stakingAmount;
        totalWeight += stakingWeight;
        enrollmentWeight += stakingWeight;
        
        emit Staked(msg.sender, stakingAmount, tier, stakingWeight, unlockTime);
    }

    function claim() external nonReentrant{
        if(fundedBudget == 0) revert NotFunded();
        uint256 claimable = earned(msg.sender);
        if(claimable == 0) revert NoReward();

        _positions[msg.sender].claimedReward += claimable;
        totalPaid += claimable;

        _rewardToken.safeTransfer(msg.sender,claimable);

        emit RewardClaimed(msg.sender, claimable);
    }

    function withdraw() external nonReentrant {
        Position storage position = _positions[msg.sender];
        if(position.principal == 0) revert NoPosition();
        if(block.timestamp < position.unlockTime) revert StillLocked();
        position.frozenReward = earned(msg.sender) + position.claimedReward;

        uint256 amount = position.principal;
        uint256 weight = position.weight;
        totalPrincipal -= amount;
        totalWeight -= weight;

        position.principal = 0;
        position.weight = 0;

        _stakingToken.safeTransfer(msg.sender, amount);

        emit Withdrawn(msg.sender, amount, weight);
    }

    function pause() external nonReentrant onlyAdmin {
        if(fundedBudget == 0) revert NotFunded();
        if(block.timestamp >= rewardStart) revert EnrollmentClosed();
        _pause();
    }

    function unpause() external nonReentrant onlyAdmin {
        if(fundedBudget == 0) revert NotFunded();
        if(block.timestamp >= rewardStart) revert EnrollmentClosed();
        _unpause();
    }

     function paused() public view override(Pausable, IStakingRewards) returns(bool) {
        return super.paused();
     }

    function status() external view returns (uint8) {
        if(fundedBudget == 0) {
            return uint8(stakingState.Unfunded);
        } else if(block.timestamp < rewardStart) {
            return uint8(stakingState.EnrollmentOpen);
        } else if(block.timestamp < rewardEnd) {
            return uint8(stakingState.RewardActive);
        }
        return uint8(stakingState.Ended);
    }

    function tierConfig(uint8 tier) public pure returns (uint256 lockDuration, uint256 multiplierBps) {
        if(tier >= 4) revert InvalidTier();
        if (tier == 0) {
            return(MILESTONE_0_DURATION,MILESTONE_0_REWARD);
        } else if (tier == 1) {
            return(MILESTONE_1_DURATION,MILESTONE_1_REWARD);
        } else if (tier == 2) {
            return(MILESTONE_2_DURATION,MILESTONE_2_REWARD);
        }
        return(MILESTONE_3_DURATION,MILESTONE_3_REWARD);
    }

    function earned(address user) public view returns (uint256) {
        Position memory position = _positions[user];
        if(!position.hasStaked) return 0;
        if(block.timestamp < rewardStart) return 0;
        if(enrollmentWeight == 0) return 0;
        if(position.principal == 0) {
            return position.frozenReward - position.claimedReward;
        }

        uint256 endTime = block.timestamp > rewardEnd ? rewardEnd : block.timestamp;
        uint256 elapsedTime = endTime - rewardStart;
        uint256 cumulativeReward = Math.mulDiv(
            elapsedTime * rewardRate,
            position.weight,
            enrollmentWeight
        );

        return cumulativeReward - position.claimedReward;
    }

    function positionOf(address user) external view returns (
        bool hasStaked,
        uint256 principal,
        uint256 weight,
        uint256 multiplierBps,
        uint256 unlockTime
        ) {
        Position memory position = _positions[user];
        return(position.hasStaked, position.principal, position.weight, position.multiplierBps, position.unlockTime);
    }

    function stakingToken() external view returns (address) {
        return address(_stakingToken);
    }
    
    function rewardToken() external view returns (address) {
        return address(_rewardToken);
    }
}