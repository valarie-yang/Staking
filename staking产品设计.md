# Fixed-Term Staking Rewards｜协议设计 V1.1

2026-12-06 · V1.1 接口与实现可行性复核稿，开发与测试尚未完成。

## 1. 产品定位与固定参数

Fixed-Term Staking Rewards 是一个固定期限、预先注资的 ERC-20 质押协议。用户在报名窗口托管 STK，选择锁期，并在统一的奖励起点之后按报名结束时的固定权重比例分享 RWD。锁仓期间可领取已赚奖励；锁仓到期后可全额提现本金，即使奖励活动尚未结束。提现前已赚但未领取的奖励仍可单独领取，提现后不再产生新奖励。每个不可升级的池支持一次年度奖励活动，不可续期。V1 聚焦单池双代币与可验证的资金账本。

| tier (uint8) | 锁期 | 倍率 | 倍率（bps，10,000 = 1×） | 100 STK 的展示权重 |
|---:|---:|---:|---:|---:|
| 0 | 30 天 | 1.1× | 11,000 | 110 |
| 1 | 90 天 | 1.3× | 13,000 | 130 |
| 2 | 180 天 | 1.5× | 15,000 | 150 |
| 3 | 365 天 | 2.0× | 20,000 | 200 |

- STK 与 RWD 是不同地址的普通 ERC-20 测试代币，各一次性发行 1,000,000 枚，18 位小数；无转账扣费、重定基及额外发行。部署在 Anvil。代币地址、管理员及倍率固定。
- 管理员一次调用 start(budgetWei) 完成注资和活动预约；先授权 RWD。
  成功时刻为 T，enrollmentStart = T + 1 小时，rewardStart = enrollmentStart + 7 天，rewardEnd = rewardStart + 365 天。
  报名区间为 [enrollmentStart, rewardStart)，发奖区间为 [rewardStart, rewardEnd)。
  报名结束即奖励开始，无需额外调用。
  报名期间本金已托管，但奖励为零；从报名开始到奖励结束共 372 天（另有注资后的 1 小时准备时间）。
  到 rewardEnd 时累计全部有效秒数，此后不增长。
- 唯一活动演示预算为 63,072 RWD，即 63,072,000,000,000,000,000,000 最小单位。
  预算须大于零、不超过 1,000,000 RWD（10²⁴ 最小单位），且 **budgetWei % 31_536_000 == 0**。
  最小合法预算为 31,536,000 wei RWD（每秒 1 wei）；最大合法预算为 floor(10²⁴ / 31,536,000) × 31,536,000 = 999,999,999,999,999,984,096,000 wei，对应速率 31,709,791,983,764,586 wei/s。
  100 万 RWD 本身余 15,904,000 wei，必须拒绝。
  365 天为固定 365×86,400 秒，不按自然年或闰年改变。
  注册活动不接受补充注资。
  合约记录本次实收 fundedBudget，rewardRate = fundedBudget / 31_536_000，演示值为每秒 0.002 RWD。
  预约成功后参数固定。
- 每个地址终身仅可成功质押一次（包括提现后）；最低 1 STK，无加仓、部分提现、锁仓到期前提现（Early Withdrawal）或续锁。unlockTime = rewardStart + 档位锁期；到期秒即可全额提现。报名期间不可撤回本金；实际托管期为所选锁期加上报名剩余时间，最多额外 7 天，界面与文档须明确告知。
- 到期仍保留原倍率。
  只有提现才扣除账面权重；发奖结束仅停止奖励累计，不自动清零本金、个人或全池权重。
  V1 在报名期间累计登记总权重 enrollmentWeight；报名截止即固定分母，无需额外交易。
  提现只减少活动权重 totalWeight，不改变登记总权重，未赚取的奖励不重新分配给其他用户。
  采用固定比例与时间计算，以保持账本简单且结算成本与人数无关，不实现到期扫描或动态降档。
  30 天档到期后仍可按 1.1× 累计 335 天（28,944,000 秒），并可随时提现；同额同时留仓时 365 天档权重约为其 1.82 倍。
  这是锁期激励取舍，不等于固定年化率。
- 无人报名时不分配奖励；已退出用户之后未赚取的预算也不分配；未分配预算及舍入残余永久留在池内。下一次独立活动需重新部署池。活动一旦成功预约，无取消、延后、重新注资或回收路径；没有参与者，或所有用户均在各自锁仓到期后且发奖结束前提现时，活动权重 totalWeight 为零，无活跃持仓再累计奖励；enrollmentWeight 保持历史登记值（无人报名时两者都为零）。仅尚未分配的预算及取整残余滞留；所有用户此前已赚但未领取的奖励仍归各自所有，可继续领取。

### 1.1 用户时间线

以报名开始为第0天：第0–7天报名并托管本金；第7天开始奖励；第37/97/187/372天分别为四档统一解锁日；第372天停止发奖。所有用户在奖励开始前均无待领奖励，选择同档的用户不因报名先后产生奖励差异。暂停不会延长报名或锁仓时间。

### 1.2 本金提现与奖励领取的区别

以下时间以 rewardStart 为第 0 天，假设用户选择 90 天档且尚未提现。

| 时间与操作 | 本金规则 | 奖励规则 |
|---|---|---|
| 第 60 天提现 | 锁仓未到期，StillLocked() | 已赚奖励不受影响，可独立 claim() |
| 第 90 天提现 | 到期，返还全部 STK | 结算至提现时刻；尚未领取的 RWD 保留 |
| 第 180 天提现（此前仍留仓） | 返还全部 STK | 结算至提现时刻，包含锁仓到期后继续留仓的有效奖励 |
| 第 365 天或之后提现 | 返还全部 STK | 只结算至 rewardEnd；已赚未领仍可领取 |
| 提现之后 | principalOf、weightOf 为 0 | 不再积累新奖励，已结算而尚未领取的 RWD 可继续 claim() |

提现成功不要求用户放弃、扣除或立即领取已赚奖励。withdraw() 只转出 STK；claim() 才转出 RWD。若提现前已领取全部奖励，且结算时没有新增金额，则提现后 earned 为 0，这是没有未领取奖励，并非没收奖励。

若所有用户均选 30 天档并在各自到期时提现，则全池仅在奖励起点后的前 30 天分配奖励；剩余 335 天没有活跃持仓，所有个人奖励冻结，登记总权重不变。以演示速率计算，前 30 天理论分配共 5,184 RWD（实际按第 4 节舍入），后 335 天的 57,888 RWD 不分配；已经赚取但未领的部分仍需保留供领取。

## 2. 权限、状态与信任边界

唯一特权角色统一称为「管理员」（admin），部署时指定非零地址（可为 EOA 或多签），不能移交、升级、改期、改倍率、改用户账本或提走任何池资产。管理员仅能注资预约、暂停及恢复质押。注资前不能暂停或恢复；注资后且尚未到 rewardStart 时可操作（包括等待开始），截止后均拒绝。重复暂停、未暂停时恢复均回滚。管理员亦可作为普通参与人，遵循完全相同的条件；普通 EOA 和合约均可参与。暂停只阻止新质押；时钟、领取与到期提现照常。奖励开始后 paused 保留最后值但无业务影响。

| status() 返回值 | 时间条件 |
|---|---|
| 0 Unfunded | 尚未成功注资 |
| 1 Scheduled | 已注资且 t < enrollmentStart |
| 2 EnrollmentOpen | enrollmentStart ≤ t < rewardStart |
| 3 RewardsActive | rewardStart ≤ t < rewardEnd |
| 4 Ended | t ≥ rewardEnd |

paused() 独立返回布尔值；status() 仅表示时间状态，EnrollmentOpen 且未暂停才表示报名开放。以链上时间即时计算，不需要定时任务。

直接 transfer 至池地址的 STK 或 RWD 不计入账本或 fundedBudget；没有 rescue 及升级路径，误转资产永久不可取回。管理员受信任会按约注资并在报名窗内合理恢复；若整个报名窗口始终暂停，可令无人参与，预算全部滞留。管理员密钥丢失后，已预约活动照常进行；若报名被暂停则无法恢复，但已质押用户仍按规则领取和提现。以上是 V1 已披露的运营风险，不是生产级运营方案。

## 3. 合约接口与错误

采用固定管理员、IERC20、IERC20Metadata、SafeERC20、ReentrancyGuard、Math.mulDiv；依赖 OpenZeppelin Contracts v5.1.0，Solidity ^0.8.28。

所有金额参数与返回值均为最小单位，内部权重为 principalWei × multiplierBps（不除以 10,000）；100 STK 的四档内部权重分别为 1.1×10²⁴、1.3×10²⁴、1.5×10²⁴、2×10²⁴。

展示权重 = 内部权重 / 10²²。

所有视图和事件均报告内部权重。


完整业务接口签名如下。参数、权限与错误顺序在后面的分项说明中保留。

~~~solidity
constructor(address stk, address rwd, address admin);
function start(uint256 budgetWei) external;
function stake(uint256 amount, uint8 tier) external;
function claim() external;
function withdraw() external;
function pause() external;
function unpause() external;
~~~

**constructor**

- 前置检查（按顺序）：
  1. 三个地址非零；两代币不同、均为合约地址且支持标准 18 位精度、固定初始供应 10²⁴ 最小单位
  2. 否则 InvalidConfiguration()
- 成功结果：固定配置

**start**

- 前置检查（按顺序）：
  1. Unauthorized()
  2. AlreadyFunded()
  3. InvalidBudget()
  4. 实收不等于预算 ReceiptMismatch()
- 成功结果：仅本次 transferFrom 的余额增量计入预算；保存预算、三个时间与速率

**stake**

- 前置检查（按顺序）：
  1. NotFunded()
  2. AlreadyStaked()
  3. EnrollmentNotStarted()
  4. EnrollmentClosed()
  5. StakingPaused()
  6. InvalidAmount()
  7. InvalidTier()
  8. ReceiptMismatch()
- 成功结果：实收等于 amount；创建本金、权重、解锁时间，永久标记 hasStaked；增加登记总权重 enrollmentWeight

**claim**

- 前置检查（按顺序）：
  1. NotFunded()
  2. NoReward()
- 成功结果：计算累计应得减已领，发放差额，增加个人累计已领与全池累计实付

**withdraw**

- 前置检查（按顺序）：
  1. NoPosition()
  2. StillLocked()
- 成功结果：到期后保存截至 min(当前时间, rewardEnd) 的累计应得奖励，再移除旧本金和旧权重，全额返还 STK；已赚未领奖励保留，之后不再新增

**pause**

- 前置检查（按顺序）：
  1. Unauthorized()
  2. NotFunded()
  3. EnrollmentClosed()
  4. AlreadyPaused()
- 成功结果：paused = true

**unpause**

- 前置检查（按顺序）：
  1. Unauthorized()
  2. NotFunded()
  3. EnrollmentClosed()
  4. NotPaused()
- 成功结果：paused = false


若采用 IERC20 类型内部变量，则以显式 address getter 实现既定 ABI；如内部使用 enum，status() 显式返回 uint8。

表中错误均为无参数自定义错误；InvalidAmount 表示 amount < 1e18，InvalidTier 表示 tier >= 4；InvalidBudget 覆盖零、超上限或整除失败。

NotFunded 表示活动尚未注资；AlreadyStaked 包含提现后再质押。

代币余额不足、授权不足及转账失败由 SafeERC20/代币原有错误传播，实收不符用 ReceiptMismatch()；所有失败整体回滚。

uint8 参数 4 至 255 可测试 InvalidTier；超出 uint8 的 ABI 输入不属于业务错误。

成功调用只改变其明确负责的状态。

构造时校验代码存在、可读 decimals/totalSupply、数值符合约定；元数据调用回滚或返回无效数据统一归类 InvalidConfiguration()（可用低级 staticcall 校验返回长度和值，避免 ABI 解码错误绕开约定）；这不是对任意 ERC-20 实现的安全认证，部署只接受已知固定供应、不可增发、无转账税、重定基、暂停、黑名单或外部转账回调的测试代币。

所有六个写入口使用同一 ReentrancyGuard；其保护错误优先于表内业务检查。

注资与质押在扣款前验证业务条件，转账实收不符则回滚，成功转账后才登记；领取和提现在转账前结清相应账本，失败自动回滚。

领取/提现只付款给 msg.sender，不允许代领或任意接收地址。

withdraw 不调用 RWD 合约，claim 不调用 STK 合约（包括余额查询）；异常转账不得阻断另一个独立动作。

注资失败保留 Unfunded，管理员可重试。


### 3.1 查询接口

**status()**

- **返回：** uint8（第2节五态）

**paused(), hasStaked(address)**

- **返回：** bool；永久质押标记提现后仍为 true

**totalPrincipal(), totalWeight()**

- **返回：** uint256；当前全池本金与内部权重

**enrollmentWeight()**

- **返回：** uint256；报名期累计登记权重；奖励启动后固定，提现不减少

**principalOf(address), weightOf(address)**

- **返回：** uint256；当前个人本金和内部权重，提现后为零

**multiplierBpsOf(address), unlockTimeOf(address)**

- **返回：** uint256；历史档位倍率与解锁时间，提现后保留；未质押者为零

**earned(address)**

- **返回：** uint256；当前累计应得减累计已领，只读

**fundedBudget(), totalPaid(), rewardRate()**

- **返回：** uint256；成功注资预算、累计实付、每秒奖励

**enrollmentStart(), rewardStart(), rewardEnd()**

- **返回：** uint256；Unix 秒，注资前为零

**stakingToken(), rewardToken(), admin()**

- **返回：** address；固定配置


### 3.2 成功事件

~~~solidity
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
~~~

- **CampaignScheduled**：注资人、实收、三个时间与速率
- **Staked**：质押人、本金、档位、内部权重、解锁秒
- **Withdrawn**：提现人、全额本金、移除的内部权重
- **RewardClaimed**：领取人、实际发放
- **Paused**：暂停人
- **Unpaused**：恢复人

每次成功操作发出对应业务事件一次；失败不保留事件。代币自身 Transfer 等事件另计。Withdrawn.weight 指移除前权重；领取不改变本金或权重。withdraw 不自动触发领取或 RewardClaimed；无奖励仍可提现。

### 3.3 函数驱动的实现模块

唯一业务源码为 StakingRewards.sol。STK/RWD 使用独立标准 ERC20；本地测试所用固定供应模板直接声明在 test/StakingRewards.t.sol 中，不属于质押协议。池不负责发币或销毁代币。以下表格是职责规格，不要求额外公开业务函数。

**固定供应资产**

- **接口 / 实现职责：** FixedSupplyToken(string name_, string symbol_, address recipient)，recipient 非零；一次性铸造 10²⁴ 最小单位，继承标准 ERC20 18位精度
- **所需状态及依赖：** ERC20 构造与内部铸造；无后续 mint
- **验收重点：** 两次部署、供应、余额、授权、转账

**配置与活动**

- **接口 / 实现职责：** StakingRewards 构造、start、status
- **所需状态及依赖：** 固定资产及管理员；预算、速率、时间戳；IERC20Metadata/SafeERC20
- **验收重点：** 非法配置、实际到账、一次预约、五态边界

**质押登记**

- **接口 / 实现职责：** stake；各档配置、个人持仓/永久登记
- **所需状态及依赖：** 本金、权重、档位、解锁时刻、全局本金及登记/活动权重
- **验收重点：** 四档、精确实收、永久单笔、报名窗口

**奖励计算**

- **接口 / 实现职责：** earned；固定报名权重比例 × 有效时间 × rewardRate − 已领（累计应得先向下取整）
- **所需状态及依赖：** Math.mulDiv、时间截断、enrollmentWeight、个人累计已领
- **验收重点：** 报名零奖励、同秒、结束、精确舍入、别人的提现不改变个人比例

**奖励转出**

- **接口 / 实现职责：** claim
- **所需状态及依赖：** 计算应领并累计已领，再转 RWD；totalPaid
- **验收重点：** 独立 STK/RWD、零奖励、重复领取、回滚

**本金转出**

- **接口 / 实现职责：** withdraw
- **所需状态及依赖：** 先冻结累计应得，再扣本金与活动权重，转 STK
- **验收重点：** 成熟、历史奖励保留、提现后无新增

**运维与可观测性**

- **接口 / 实现职责：** pause/unpause，全部查询与事件
- **所需状态及依赖：** 固定 admin 与独立 paused；业务错误及事件
- **验收重点：** 管理权限、状态顺序、暂停不影响资金退出


固定管理员不是可转移所有者；避免引入未授权的 ownership-transfer/renounce 或通用 rescue。暂停采用独立布尔位和规格规定的错误，避免库默认的暂停错误覆盖业务检查顺序。部署后可切换转账行为的 mock 仅用于模拟不支持的代币故障，不改变正式资产假设。

逐步实现依赖：①固定供应代币与池配置 → ②start/status 与时间、预算 → ③stake 与四档状态 → ④按固定比例计算 earned（单人再多人） → ⑤claim/withdraw（先结算再变更余额）→ ⑥pause/unpause、查询和事件 → ⑦逐项验证 §6 的时间、会计、失败及不变式。步骤之间可增加小范围测试，不必等待整个项目写完。

## 4. 奖励账本与架构

一个 StakingRewards 业务合约，使用两个独立 ERC20 代币地址。报名期间每次成功质押将内部权重分别加入 totalWeight（活跃权重）及 enrollmentWeight（登记总权重）；报名截止后因不允许新质押、且提现只减少 totalWeight，enrollmentWeight 自动固定。无需调用额外函数或在奖励开始时遍历用户。

个人账本保存本金、内部权重、档位、解锁秒、永久质押标记及累计已领 RWD；提现时保存最终累计应得奖励。

全局记录 totalPrincipal、totalWeight、enrollmentWeight、fundedBudget、totalPaid、rewardRate、三个时间与暂停标志。

无全局累计指数、个人检查点或分段结算。

未注资、未质押或奖励尚未开始时 earned 为0；未质押者所有个人查询为零。

提现后 principalOf/weightOf 为零，历史倍率/解锁时刻及应得奖励保持可读；所有查询不写状态。


### 4.1 直接计算奖励

定义：

- W = enrollmentWeight，w = 用户当前内部权重（只用于尚未提现的用户）。
- 当前有效秒数 d = max(0, min(block.timestamp, rewardEnd) − rewardStart)（在时间不足时先分支，避免无符号减法下溢）。
- 累计应得 = floor(d × rewardRate × w / W)。W=0 或用户未质押时返回0；已提现者使用保存的最终累计应得，不再随时间变化。
- earned = 累计应得 − 个人累计已领。claim 只支付该差额，更新个人累计已领与 totalPaid；withdraw 先冻结累计应得，再清零本金及活动权重并返还 STK。
- 使用 Math.mulDiv(d × rewardRate, w, W)，只在最后一步向下取整；累计值减已领，避免重复领取或分次领取造成重复舍入。W≤2×10²⁸，d×rewardRate≤10²⁴；计算不会超发。无参与者或已退出用户剩余奖励留池。

例：A 和 B 各质押100 STK，A=30天、B=365天，权重110:200，分母310。发奖15,500秒累计31 RWD，A=11 RWD，B=20 RWD。A 到期提现后，其累计应得冻结；B 依旧按200/310累计，不因 A 退出变成100%分配。若 B 留到结束，其累计应得为 floor(63,072 RWD × 200 / 310)（按 wei 取整）。这是固定比例，不保证固定 APY，也不重新分配退出用户未赚取的奖励。

此方案适用于本协议所有质押均发生于奖励开始前的规则；不会用于发奖期间可加仓、加入或动态重分配的协议。

## 5. 竞品依据与取舍

**Credefi ProfitShare**

- **参考机制：** 30/90/180/360 天，2/3/4/6×，另有等级系数
- **本设计取舍：** 仅采用锁期权重

**Destra**

- **参考机制：** 30/90/180/360 天，1/2/3/4 权重，按期资格与提前退出罚金
- **本设计取舍：** 本项目无提前提现，不对到期留仓降档

**ZND**

- **参考机制：** 四档期限、权重及会员等级；§7.2 到解锁日停止参与（此前评审提供）
- **本设计取舍：** 固定预算按权重分配，到期仍留仓继续累计

**ChainGPT Pad**

- **参考机制：** 官方帮助 2026-11-11 列 11 池：45天1×、90天1.3×、180天1.5×、365天2×；另有3年3×、2年2.5×、1年2.2×、180天1.7×、90天1.4×、45天1.1×、第二个3年3×
- **本设计取舍：** 倍率是 Launchpad 等级积分系数；原始四档首档为1×，1.1×来自另一个45天池。本协议四档倍率独立选定

**Frax 早期 Staking Contracts**

- **参考机制：** 时间加权、用户指数结算、到期可提现；早期实现到期倍率回落1×（此前评审提供）
- **本设计取舍：** 四个固定倍率，到期不降档，简化结算


[Credefi 官方产品说明](https://www.credefi.io/news/how-to-calculate-your-earnings-in-credefis-profitshare-pool) · [ChainGPT 官方帮助](https://help.chaingpt.org/article/chaingpt-pad-staking-pools) · [Destra 官方技术说明](https://github.com/DestraNetwork/destra-staking-contracts/blob/main/TECHNICAL_DESCRIPTION.md#constants) · [ZND 官方协议](https://assets.znd.co/agreements/en/staking-terms-and-conditions.pdf#page=5) · [Frax 早期质押文档](https://docs.frax.finance/frax-v1-original/staking)

ChainGPT 官方帮助及 Frax 早期文档已于 2026-11-28 查看；ZND 协议当时访问失败，其到期规则来自此前评审，未独立复核。到期保留倍率的差异与量化后果见第1节。

奖励周期另参考 [Synthetix SIP-68](https://github.com/Synthetixio/SIPs/blob/master/content/sips/sip-68.md) 的独立奖励时长及 [Uniswap V3 Staker](https://developers.uniswap.org/docs/protocols/v3/concepts/liquidity-mining) 的固定激励预算和时间窗。

两者均不规定本项目的7天提前报名或365天奖励期。

本协议选择先报名、后统一发奖，以确保最长档位的完整奖励参与窗口；这些为独立产品决策。


## 6. Foundry 验收标准（编写要求）

1. **预算及初始化**：演示预算注资成功，断言实收、fundedBudget、rewardRate、三个时间和 CampaignScheduled 全参数。零预算、超过上限、不能整除、重复注资、非管理员注资、授权不足和实收不符分别断言对应错误及状态不变。预先误转 RWD 不计入预算。
2. **四档验证**：独立覆盖 tier 0/1/2/3，同样 100 STK 断言各自的 11000/13000/15000/20000 bps、内部权重、基于 rewardStart 的 30/90/180/365 天解锁时间；每档分别验证到期前一秒 StillLocked、到期秒提现成功。tier=4 或255 断言 InvalidTier。零金额及不足1 STK 断言 InvalidAmount。
3. **时间、权重与奖励**：A=30天、B=365天，各100 STK；分别在报名首秒与末秒加入，报名期间 earned 均为零，rewardStart 时均为零；rewardStart+15,500秒时分别得到11/20 RWD。A 到期后继续留仓权重不变；提现后 B 仍按 200/310 累计奖励，A 的未赚部分不再分配，A 已赚奖励仍可领取。无人报名或所有持仓均在锁仓到期后提现之后的无权重时段不分配奖励；此前已赚未领奖励不受影响。验证 enrollmentStart-1、enrollmentStart、rewardStart-1、rewardStart 四个报名边界，截止秒新地址质押回滚；最后一秒报名的365天档在 rewardEnd 恰好解锁，rewardEnd-1 仍不可提现。断言 earned 在 rewardEnd 与 rewardEnd+1 完全一致（中间无写操作），结束后可领取历史奖励。同地址持仓中及提现后均断言 AlreadyStaked；永久标记检查优先于报名时间检查。
4. **管理与失败**：非管理员分别调用 start/pause/unpause 断言 Unauthorized；注资前暂停/恢复 NotFunded；重复 pause 为 AlreadyPaused，重复 unpause 为 NotPaused；报名截止后两者均 EnrollmentClosed；暂停时质押 StakingPaused，正常领取和到期提现仍成功（保留暂停位至到期）。无仓提现 NoPosition、无奖励领取 NoReward、报名未开始 EnrollmentNotStarted、未注资 stake/claim NotFunded。每次失败核对本金、权重、预算、余额、待领和累计实付未被修改（同一时间点）。成功领取后同秒再次领取 NoReward。
5. **查询与事件**：覆盖 5 个 status 值及独立 paused 位；逐项检查第3.1节所有视图的初始、注资、质押、领取、提现后读数；逐一断言第3.2节六种事件名称、indexed 地址及全部参数。直接误转的 STK/RWD 不增加用户本金、权重或预算。
6. **账本恒等式与预算**：对测试中所有参与地址逐次断言 totalPrincipal == Σ principalOf(i)，totalWeight == Σ weightOf(i)，enrollmentWeight == Σ 历史登记权重且报名截止后保持不变，以及 STK.balanceOf(pool) ≥ totalPrincipal，totalPaid + Σ earned(i) ≤ fundedBudget，RWD.balanceOf(pool) ≥ fundedBudget - totalPaid。检查代币实际余额变化等于领取/提现金额。注意本金与权重求和仅在测试端进行。
7. **精度与比例验收**：独立计算每个用户截至当前或提现时的理论累计应得（固定登记总权重分母）；每位用户的累计实付+待领必须精确等于该理论值向下取整至 wei，相对各用户实际有资格赚取的理论总额（不包含尚未赚取/不分配的预算），N>0 时全池舍入损失小于 N wei；N=0 时为0。不得仅以不超预算作为充分断言。三名同权重、正常预算发奖1秒，每人666,666,666,666,666 wei，总额少2 wei。仅有一个报名地址且留仓完整365天时累计精确等于预算。对 A/B 场景，分别检查 A 到期提现前后 B 的累计奖励不突变、后续每秒仍为200/310份额；A 的未获配剩余不转给 B。重复领、频繁领与一次领截至同一时刻的累计实付+应领必须完全一致。

### 6.1 终审补充：关键边界矩阵

**Unfunded**

- **start（管理员）：** 合法预算可成功
- **stake（新地址）：** NotFunded
- **claim：** NotFunded
- **withdraw：** NoPosition
- **pause/unpause（管理员）：** NotFunded

**Scheduled**

- **start（管理员）：** AlreadyFunded
- **stake（新地址）：** EnrollmentNotStarted
- **claim：** NoReward
- **withdraw：** NoPosition
- **pause/unpause（管理员）：** 按暂停位

**EnrollmentOpen**

- **start（管理员）：** AlreadyFunded
- **stake（新地址）：** 未暂停且参数合法可成功
- **claim：** NoReward
- **withdraw：** 持仓 StillLocked / 无仓 NoPosition
- **pause/unpause（管理员）：** 按暂停位

**RewardsActive**

- **start（管理员）：** AlreadyFunded
- **stake（新地址）：** EnrollmentClosed
- **claim：** 有应领可成功，否则 NoReward
- **withdraw：** 到期可成功，否则 StillLocked / 无仓 NoPosition
- **pause/unpause（管理员）：** EnrollmentClosed

**Ended**

- **start（管理员）：** AlreadyFunded
- **stake（新地址）：** EnrollmentClosed
- **claim：** 历史应领可成功，否则 NoReward
- **withdraw：** 有仓可成功，否则 NoPosition
- **pause/unpause（管理员）：** EnrollmentClosed


非管理员管理调用优先 Unauthorized；已质押地址在已注资后优先 AlreadyStaked（包括暂停、截止、提现后）；仅在合法管理窗口内，同状态重复 pause/unpause 分别 AlreadyPaused/NotPaused。暂停位为 true 不改变上述 claim 和 withdraw 规则。

**最小/最大合法预算及相邻非法值**

- 最小 31,536,000 wei、最大整除预算通过；
- 0、最小−1、最小+1、最大+1、最大+31,536,000（可整除但超上限）、发行上限本身及上限+1 拒绝，速率精确

**1 STK−1、1 STK、1 STK+1**

- 分别拒绝、通过、通过；
- 各用不同地址，内部权重对应原始单位

**无人报名到活动结束**

- 全时段 status 正常变化；
- totalPrincipal/totalWeight/enrollmentWeight/totalPaid/earned 都为0；
- 奖励预算留池

**全部用户在锁仓到期后、发奖结束前提现**

- 所有人选30天档，到期后全部提现。
- 提现前记录各自 earned、余额与 totalPaid；
- 最后一次提现后 totalPrincipal=totalWeight=0，所有 principalOf/weightOf=0，但 enrollmentWeight 等于报名截止值，STK 本金全额返还、totalPaid 不变，各自 earned 保留，继续推进至 rewardEnd 仍等于原应领；
- 分别 claim 后 earned 为0、实付与原应领一致。
- 剩余未分配预算留池；
- 报名已在 rewardStart 截止，不会因权重归零重新开放

**rewardStart−1、rewardStart、rewardStart+1**

- 报名截止前不发奖，起点仍为零；
- 第一秒仅从统一起点累计

**rewardEnd 同秒的 claim→withdraw 和 withdraw→claim**

- 采用两个相同初始化场景比较；
- 用于精确算例时本金、奖励、权重、事件参数及最终读数等价（事件顺序随调用顺序变化）；
- 提现不依赖奖励转账成功

**发奖结束仍未提现**

- 未提现本金与对应权重保留，earned 不再增长；
- 随后提现扣除原权重

**最小预算、三人非整除、频繁/一次结算对照**

- 最小预算三名各100 STK/30天，起点+1秒各earned=0，claim NoReward；
- +3秒首次领取1 wei，同秒再领NoReward；
- 单用户在+1秒获得1 wei。
- 正常预算三人案例每人666,666,666,666,666 wei。
- 领取频次不改变截至同一秒的累计应得；
- 每人累计向下取整误差不足1 wei

**上限权重**

- 最大供应量同一地址或多人分配，乘法和结算正确，所有账本恒等式成立

**无效部署**

- 零地址、相同代币、EOA代币地址、无效元数据、精度/供应不符；
- 均 InvalidConfiguration

**误转及失败转账**

- 注资前、活动中、结束后误转 STK/RWD 不增加权益；
- STK/RWD 转入测试返回 false、回滚、不足余额/授权、实收差异 ReceiptMismatch；
- 转出测试返回 false、回滚或池余额不足（无用户授权要求，底层错误传播）；
- 正常代币验证实际收付余额变化；
- RWD 付款失败时成熟本金仍可独立提现，STK 付款失败时可独立领取，历史账本和事件原子回滚

**错误优先级**

- 同时满足多个失败条件时断言表约定的选择，未授权优先、重复质押优先、报名时间优先于暂停

**同秒顺序与全期单人**

- 两名到期持有人同秒提现顺序互换，精确案例最终等价；
- 同秒先暂停再质押回滚、先质押再暂停已登记持仓有效；
- 仅一人报名且持有完整365天精确获得全预算

**全程暂停与管理员参与**

- 无人报名，预算保留；
- 管理员作为普通用户遵循相同 stake/claim/withdraw 规则


## 7. 项目交付与版本边界

计划仓库结构：

- README.md：协议概览、架构、操作指南、参数和风险说明。
- src/StakingRewards.sol：资金托管及奖励账本。
- test/StakingRewards.t.sol：功能、时间边界与账本验收；在同文件声明固定供应 ERC20 测试模板及必要的异常代币替身，不另建辅助文件。正式池只接收已部署的两种代币地址。
- foundry.toml：编译及测试配置（待配置，当前未创建）。

交付顺序按 §3.3 的依赖顺序。先固定验收规格，再完成源码及接口，随后编写并运行 Foundry 测试。当前 src 与 test 均为待实现文件，不宣称通过编译。V1 不包含多期续约、NFT/SBT 加成、多池、自动复投、治理或可升级架构。当前为设计规格，尚无已发布生产部署或已通过审计的声明。

## 8. 版本变更记录

- V1 年度活动：四档为30/90/180/365天；报名提前7天，统一开始发奖及计算锁期，固定365天奖励窗口。
- 预算与速率同步调整，保留显式实收、单活动限制、固定管理员、六类事件、自定义错误、五态及独立暂停位。
- 验收覆盖四档、报名无奖励、统一解锁、期末时间边界、账本恒等式与累计奖励向下取整；无新增资产类型或复杂运营模块。
- 2026-12-03：终审明确极小/极大预算、状态×操作矩阵、定点舍入、发奖结束后账面权重、部署资产约束及失败回滚。
- 2026-12-06：简化奖励为报名截止固定比例，去除原累计奖励指数；提现后不重分配未赚预算。只保留一个协议源码文件，测试代币模板为测试专用，最终收敛到同一个 .t.sol 文件中。
