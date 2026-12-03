# Fixed-Term Staking Rewards｜协议设计 V1

2026-12-03 · V1 设计终审修订稿，开发与测试尚未完成。

## 1. 产品定位与固定参数

Fixed-Term Staking Rewards 是一个固定期限、预先注资的 ERC-20 质押协议。用户在报名窗口托管 STK，选择锁期，并在统一的奖励起点之后按相对权重分享 RWD。锁仓期间可领取已赚奖励；锁仓到期后可全额提现本金，即使奖励活动尚未结束。提现前已赚但未领取的奖励仍可单独领取，提现后不再产生新奖励。每个不可升级的池支持一次年度奖励活动，不可续期。V1 聚焦单池双代币与可验证的资金账本。

| tier (uint8) | 锁期 | 倍率 | 倍率（bps，10,000 = 1×） | 100 STK 的展示权重 |
|---:|---:|---:|---:|---:|
| 0 | 30 天 | 1.1× | 11,000 | 110 |
| 1 | 90 天 | 1.3× | 13,000 | 130 |
| 2 | 180 天 | 1.5× | 15,000 | 150 |
| 3 | 365 天 | 2.0× | 20,000 | 200 |

- STK 与 RWD 是不同地址的普通 ERC-20 测试代币，各一次性发行 1,000,000 枚，18 位小数；无转账扣费、重定基及额外发行。部署在 Anvil。代币地址、管理员及倍率固定。
- 管理员一次调用 start(budgetWei) 完成注资和活动预约；先授权 RWD。成功时刻为 T，enrollmentStart = T + 1 小时，rewardStart = enrollmentStart + 7 天，rewardEnd = rewardStart + 365 天。报名区间为 [enrollmentStart, rewardStart)，发奖区间为 [rewardStart, rewardEnd)。报名结束即奖励开始，无需额外调用。报名期间本金已托管，但奖励为零；从报名开始到奖励结束共 372 天（另有注资后的 1 小时准备时间）。到 rewardEnd 时累计全部有效秒数，此后不增长。
- 唯一活动演示预算为 63,072 RWD，即 63,072,000,000,000,000,000,000 最小单位。预算须大于零、不超过 1,000,000 RWD（10²⁴ 最小单位），且 **budgetWei % 31_536_000 == 0**。最小合法预算为 31,536,000 wei RWD（每秒 1 wei）；最大合法预算为 floor(10²⁴ / 31,536,000) × 31,536,000 = 999,999,999,999,999,984,096,000 wei，对应速率 31,709,791,983,764,586 wei/s。100 万 RWD 本身余 15,904,000 wei，必须拒绝。365 天为固定 365×86,400 秒，不按自然年或闰年改变。注册活动不接受补充注资。合约记录本次实收 fundedBudget，rewardRate = fundedBudget / 31_536_000，演示值为每秒 0.002 RWD。预约成功后参数固定。
- 每个地址终身仅可成功质押一次（包括提现后）；最低 1 STK，无加仓、部分提现、锁仓到期前提现（Early Withdrawal）或续锁。unlockTime = rewardStart + 档位锁期；到期秒即可全额提现。报名期间不可撤回本金；实际托管期为所选锁期加上报名剩余时间，最多额外 7 天，界面与文档须明确告知。
- 到期仍保留原倍率。只有提现才扣除账面权重；发奖结束仅停止指数增长，不自动清零本金、个人或全池权重。V1 采用固定权重以保持账本简单且结算成本与人数无关，不实现到期扫描或动态降档。30 天档到期后仍可按 1.1× 累计 335 天（28,944,000 秒），并可随时提现；同额同时留仓时 365 天档权重约为其 1.82 倍。这是锁期激励取舍，不等于固定年化率。
- 无权重时段不分配奖励；未分配预算及舍入残余永久留在池内。下一次独立活动需重新部署池。活动一旦成功预约，无取消、延后、重新注资或回收路径；没有参与者，或所有用户均在各自锁仓到期后且发奖结束前提现时，全池权重为零，后续时段不再分配奖励。仅尚未分配的预算及取整残余滞留；所有用户此前已赚但未领取的奖励仍归各自所有，可继续领取。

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

若所有用户均选 30 天档并在各自到期时提现，则全池仅在奖励起点后的前 30 天分配奖励；剩余 335 天没有活跃权重，不再产生可分配奖励。以演示速率计算，前 30 天理论分配共 5,184 RWD（实际按第 4 节舍入），后 335 天的 57,888 RWD 不分配；已经赚取但未领的部分仍需保留供领取。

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

采用固定管理员、IERC20、SafeERC20、ReentrancyGuard；依赖 OpenZeppelin Contracts v5.1.0，Solidity ^0.8.28。所有金额参数与返回值均为最小单位，内部权重为 principalWei × multiplierBps（不除以 10,000）；100 STK 的四档内部权重分别为 1.1×10²⁴、1.3×10²⁴、1.5×10²⁴、2×10²⁴。展示权重 = 内部权重 / 10²²。所有视图和事件均报告内部权重。

| 写接口 | 前置检查（按列出顺序） | 成功结果 |
|---|---|---|
| constructor(address stk, address rwd, address admin) | 三个地址非零；两代币不同、均为合约地址且支持标准 18 位精度、固定初始供应 10²⁴ 最小单位，否则 InvalidConfiguration() | 固定配置 |
| start(uint256 budgetWei) | Unauthorized(), AlreadyFunded(), InvalidBudget(), 实收不等于预算 ReceiptMismatch() | 仅本次 transferFrom 的余额增量计入预算；保存预算、三个时间、速率与结算起点 |
| stake(uint256 amount, uint8 tier) | NotFunded(), AlreadyStaked(), EnrollmentNotStarted(), EnrollmentClosed(), StakingPaused(), InvalidAmount(), InvalidTier(), ReceiptMismatch() | 实收等于 amount；创建本金、权重、解锁时间，永久标记 hasStaked |
| claim() | NotFunded(), NoReward() | 结算并发放全部待领奖励；清零个人待领并增加累计实付 |
| withdraw() | NoPosition(), StillLocked() | 到期后结算至 min(当前时间, rewardEnd)，再移除旧本金和旧权重，全额返还 STK；已赚未领奖励保留，之后不再新增 |
| pause() | Unauthorized(), NotFunded(), EnrollmentClosed(), AlreadyPaused() | paused = true |
| unpause() | Unauthorized(), NotFunded(), EnrollmentClosed(), NotPaused() | paused = false |

表中错误均为无参数自定义错误；InvalidAmount 表示 amount < 1e18，InvalidTier 表示 tier >= 4；InvalidBudget 覆盖零、超上限或整除失败。NotFunded 表示活动尚未注资；AlreadyStaked 包含提现后再质押。代币余额不足、授权不足及转账失败由 SafeERC20/代币原有错误传播，实收不符用 ReceiptMismatch()；所有失败整体回滚。uint8 参数 4 至 255 可测试 InvalidTier；超出 uint8 的 ABI 输入不属于业务错误。成功调用只改变其明确负责的状态。构造时校验代码存在、可读 decimals/totalSupply、数值符合约定；这不是对任意 ERC-20 实现的安全认证，部署只接受已知固定供应、不可增发、无转账税、重定基、暂停、黑名单或外部转账回调的测试代币。所有六个写入口使用同一 ReentrancyGuard；其保护错误优先于表内业务检查。注资与质押在扣款前验证业务条件，转账实收不符则回滚，成功转账后才登记；领取和提现在转账前结清相应账本，失败自动回滚。领取/提现只付款给 msg.sender，不允许代领或任意接收地址。withdraw 不调用 RWD 合约，claim 不调用 STK 合约（包括余额查询）；异常转账不得阻断另一个独立动作。注资失败保留 Unfunded，管理员可重试。

### 3.1 查询接口

| 视图 | 返回 |
|---|---|
| status() | uint8（第2节五态） |
| paused(), hasStaked(address) | bool；永久质押标记提现后仍为 true |
| totalPrincipal(), totalWeight() | uint256；当前全池本金与内部权重 |
| principalOf(address), weightOf(address) | uint256；当前个人本金和内部权重，提现后为零 |
| multiplierBpsOf(address), unlockTimeOf(address) | uint256；历史档位倍率与解锁时间，提现后保留；未质押者为零 |
| earned(address) | uint256；当前待领奖励（含尚未写入的结算），只读 |
| fundedBudget(), totalPaid(), rewardRate() | uint256；成功注资预算、累计实付、每秒奖励 |
| enrollmentStart(), rewardStart(), rewardEnd() | uint256；Unix 秒，注资前为零 |
| stakingToken(), rewardToken(), admin() | address；固定配置 |

### 3.2 成功事件

| 事件签名 | 参数含义 |
|---|---|
| CampaignScheduled(address indexed admin, uint256 budget, uint256 enrollmentStart, uint256 rewardStart, uint256 rewardEnd, uint256 rewardRate) | 注资人、实收、三个时间与速率 |
| Staked(address indexed user, uint256 amount, uint8 tier, uint256 weight, uint256 unlockTime) | 质押人、本金、档位、内部权重、解锁秒 |
| Withdrawn(address indexed user, uint256 amount, uint256 weight) | 提现人、全额本金、移除的内部权重 |
| RewardClaimed(address indexed user, uint256 amount) | 领取人、实际发放 |
| Paused(address indexed admin) | 暂停人 |
| Unpaused(address indexed admin) | 恢复人 |

每次成功操作发出对应业务事件一次；失败不保留事件。代币自身 Transfer 等事件另计。Withdrawn.weight 指移除前权重；领取不改变本金或权重。withdraw 不自动触发领取或 RewardClaimed；无奖励仍可提现。

## 4. 奖励账本与架构

两个测试代币 + 一个 StakingRewards 池；Foundry / Anvil 用于验收。所有业务调用访问固定数量的账本项，不遍历用户。全局账本记录 totalPrincipal、totalWeight、fundedBudget、totalPaid、累计奖励指数、最后更新时间；个人账本记录本金、权重、档位、解锁秒、永久质押标记、个人指数检查点、已记账未领金额。未注资时 earned 对任意地址返回零，不读取未初始化时间做减法；所有从未参与者个人查询字段为零，hasStaked=false；注资前所有时间、预算、速率、全局账本均为零、paused=false；提现并领取完后 earned=0，历史倍率和解锁时刻保持。重复读取 view 不推进账本。成功预约标志可由 fundedBudget>0 推导。

指数精度 P = 10³⁶。注资时最后更新时间设为 rewardStart。每次成功质押、领取、提现先把全局结算推进到 max(rewardStart, min(t,rewardEnd))；报名期间有效秒数恒为零，所有用户的本金与权重可在奖励开始前完成登记；有权重时指数增量 = floor(有效秒数 × rewardRate × P / totalWeight)，无权重时只推进时钟。个人按旧权重结算 floor(旧权重 × 指数差 / P)，更新检查点后再变动本金/权重或发送资金。使用全精度乘除；所有舍入向下。earned 按相同口径预览，不写账本。暂停/恢复不改变奖励规则，无须结算。转账失败整体回滚。提现后权重为零，但历史应领仍保留；发奖结束后权重仍表示未提现本金对应的账面权重，不能因 Ended 而改变恒等式。

### 4.1 定点计算细则

设 P=10³⁶，G 为累计指数，L 为最后更新时间。注资前 G=L=0，成功注资后 G=0、L=rewardStart。有效时间 t'=max(rewardStart,min(block.timestamp,rewardEnd))，仅在已注资且 t'≥L 的正常单调链上时钟下结算。每个有权重区间增量 ΔG=floor((t'−L)×rate×P/totalWeight)，无权重时 ΔG=0；L 始终推进到 t'。用户待领=已记账额+floor(weight×(G_current−userCheckpoint)/P)，首次入金设置检查点到当前指数；提现前用旧权重结算，领取后清零已记账额。失败调用（含 NoReward）不会推进任何账本。不得使用区块倒拨作为业务操作。

全局与个人均按结算分段向下取整，允许微量舍入误差随成功结算次数变化；V1 不结转小数余数。这不是收益精确到任意 1 wei 或与领取频率完全无关的保证。只有每个相关全局和个人乘除都整除的案例要求精确相等。即使理想分配为整数，也可能因指数截断少 1 wei。预算最低档每秒 1 wei、单用户 1 STK 的 1.1× 档，在第一秒预览为 0，领取应 NoReward 且不修改账本；随着时间累积再可领取。

边界上 totalWeight≤2×10²⁸，rewardRate×有效秒数≤fundedBudget≤10²⁴，故累计发放预算乘 P≤10⁶⁰；全精度乘除避免中间值风险。测试参考模型保留有理数精度，对每个用户和全池独立计算。

例：A 和 B 同秒各质押 100 STK，A 选 30 天，B 选 365 天。两人在报名期登记，以下 15,500 秒从 rewardStart 起计算。展示权重 110:200，15,500 秒共 31 RWD，分别获得 11、20 RWD。倍率只决定相对份额，所有人选同档时倍率抵消。

## 5. 竞品依据与取舍

| 项目 | 参考机制 | 本设计取舍 |
|---|---|---|
| Credefi ProfitShare | 30/90/180/360 天，2/3/4/6×，另有等级系数 | 仅采用锁期权重 |
| Destra | 30/90/180/360 天，1/2/3/4 权重，按期资格与提前退出罚金 | 本项目无提前提现，不对到期留仓降档 |
| ZND | 四档期限、权重及会员等级；§7.2 到解锁日停止参与（此前评审提供） | 固定预算按权重分配，到期仍留仓继续累计 |
| ChainGPT Pad | 官方帮助 2026-11-11 列 11 池：45天1×、90天1.3×、180天1.5×、365天2×；另有3年3×、2年2.5×、1年2.2×、180天1.7×、90天1.4×、45天1.1×、第二个3年3× | 倍率是 Launchpad 等级积分系数；原始四档首档为1×，1.1×来自另一个45天池。本协议四档倍率独立选定 |
| Frax 早期 Staking Contracts | 时间加权、用户指数结算、到期可提现；早期实现到期倍率回落1×（此前评审提供） | 四个固定倍率，到期不降档，简化结算 |

[Credefi 官方产品说明](https://www.credefi.io/news/how-to-calculate-your-earnings-in-credefis-profitshare-pool) · [ChainGPT 官方帮助](https://help.chaingpt.org/article/chaingpt-pad-staking-pools) · [Destra 官方技术说明](https://github.com/DestraNetwork/destra-staking-contracts/blob/main/TECHNICAL_DESCRIPTION.md#constants) · [ZND 官方协议](https://assets.znd.co/agreements/en/staking-terms-and-conditions.pdf#page=5) · [Frax 早期质押文档](https://docs.frax.finance/frax-v1-original/staking)

ChainGPT 官方帮助及 Frax 早期文档已于 2026-11-28 查看；ZND 协议当时访问失败，其到期规则来自此前评审，未独立复核。到期保留倍率的差异与量化后果见第1节。

奖励周期另参考 [Synthetix SIP-68](https://github.com/Synthetixio/SIPs/blob/master/content/sips/sip-68.md) 的独立奖励时长及 [Uniswap V3 Staker](https://developers.uniswap.org/docs/protocols/v3/concepts/liquidity-mining) 的固定激励预算和时间窗。两者均不规定本项目的7天提前报名或365天奖励期。本协议选择先报名、后统一发奖，以确保最长档位的完整奖励参与窗口；这些为独立产品决策。

## 6. Foundry 验收标准（编写要求）

1. **预算及初始化**：演示预算注资成功，断言实收、fundedBudget、rewardRate、三个时间和 CampaignScheduled 全参数。零预算、超过上限、不能整除、重复注资、非管理员注资、授权不足和实收不符分别断言对应错误及状态不变。预先误转 RWD 不计入预算。
2. **四档验证**：独立覆盖 tier 0/1/2/3，同样 100 STK 断言各自的 11000/13000/15000/20000 bps、内部权重、基于 rewardStart 的 30/90/180/365 天解锁时间；每档分别验证到期前一秒 StillLocked、到期秒提现成功。tier=4 或255 断言 InvalidTier。零金额及不足1 STK 断言 InvalidAmount。
3. **时间、权重与奖励**：A=30天、B=365天，各100 STK；分别在报名首秒与末秒加入，报名期间 earned 均为零，rewardStart 时均为零；rewardStart+15,500秒时分别得到11/20 RWD。A 到期后继续留仓权重不变；提现后 B 独享后续有权重时段的奖励，A 已赚奖励仍可领取。无人报名或所有持仓均在锁仓到期后提现之后的无权重时段不分配奖励；此前已赚未领奖励不受影响。验证 enrollmentStart-1、enrollmentStart、rewardStart-1、rewardStart 四个报名边界，截止秒新地址质押回滚；最后一秒报名的365天档在 rewardEnd 恰好解锁，rewardEnd-1 仍不可提现。断言 earned 在 rewardEnd 与 rewardEnd+1 完全一致（中间无写操作），结束后可领取历史奖励。同地址持仓中及提现后均断言 AlreadyStaked；永久标记检查优先于报名时间检查。
4. **管理与失败**：非管理员分别调用 start/pause/unpause 断言 Unauthorized；注资前暂停/恢复 NotFunded；重复 pause 为 AlreadyPaused，重复 unpause 为 NotPaused；报名截止后两者均 EnrollmentClosed；暂停时质押 StakingPaused，正常领取和到期提现仍成功（保留暂停位至到期）。无仓提现 NoPosition、无奖励领取 NoReward、报名未开始 EnrollmentNotStarted、未注资 stake/claim NotFunded。每次失败核对本金、权重、预算、余额、待领和累计实付未被修改（同一时间点）。成功领取后同秒再次领取 NoReward。
5. **查询与事件**：覆盖 5 个 status 值及独立 paused 位；逐项检查第3.1节所有视图的初始、注资、质押、领取、提现后读数；逐一断言第3.2节六种事件名称、indexed 地址及全部参数。直接误转的 STK/RWD 不增加用户本金、权重或预算。
6. **账本恒等式与预算**：对测试中所有参与地址逐次断言 totalPrincipal == Σ principalOf(i)，totalWeight == Σ weightOf(i)，以及 STK.balanceOf(pool) ≥ totalPrincipal，totalPaid + Σ earned(i) ≤ fundedBudget，RWD.balanceOf(pool) ≥ fundedBudget - totalPaid。检查代币实际余额变化等于领取/提现金额。注意本金与权重求和仅在测试端进行。
7. **精度双向验收**：对每个有权重时间区间建立独立有理数参考值，分配总额 E = Σ(有效秒数 × rewardRate)，排除无人区间，比较每个用户的累计实付+待领及全体合计；每个相关指数增量和个人结算均精确可整除的案例必须完全相等。非整除案例可用 3 个相同权重用户、1 秒后统一查询：每人应为 floor(2×10¹⁵/3) = 666,666,666,666,666 wei，总额少 2 wei。一般有限测试轨迹中，令 K 为非零权重指数更新区间数（含最终预览区间），M 为个人结算及最终预览的次数；因 totalWeight ≤ 10⁶×10¹⁸×20,000 = 2×10²⁸ < P，每个全局舍入区间损失不足1 wei，每次个人舍入损失不足1 wei。故 0 ≤ E - (totalPaid + Σ earned(i)) ≤ K + M wei；单用户也用独立参考值下界和上界核验，不能只验证无超发。以测试轨迹实际次数计数，不以预算作误差上界。个人理想累计值减已付与待领之和≤K+M_i wei（M_i 为该用户结算及最终预览次数），且不得多付。

### 6.1 终审补充：关键边界矩阵

| 状态 | start（管理员） | stake（新地址） | claim | withdraw | pause/unpause（管理员） |
|---|---|---|---|---|---|
| Unfunded | 合法预算可成功 | NotFunded | NotFunded | NoPosition | NotFunded |
| Scheduled | AlreadyFunded | EnrollmentNotStarted | NoReward | NoPosition | 按暂停位 |
| EnrollmentOpen | AlreadyFunded | 未暂停且参数合法可成功 | NoReward | 持仓 StillLocked / 无仓 NoPosition | 按暂停位 |
| RewardsActive | AlreadyFunded | EnrollmentClosed | 有应领可成功，否则 NoReward | 到期可成功，否则 StillLocked / 无仓 NoPosition | EnrollmentClosed |
| Ended | AlreadyFunded | EnrollmentClosed | 历史应领可成功，否则 NoReward | 有仓可成功，否则 NoPosition | EnrollmentClosed |

非管理员管理调用优先 Unauthorized；已质押地址在已注资后优先 AlreadyStaked（包括暂停、截止、提现后）；同一状态重复 pause/unpause 分别 AlreadyPaused/NotPaused。暂停位为 true 不改变上述 claim 和 withdraw 规则。

| 补充验收 | 预期 |
|---|---|
| 最小/最大合法预算及相邻非法值 | 最小 31,536,000 wei、最大整除预算通过；0、最小−1、最小+1、最大+1、最大+31,536,000（可整除但超上限）、发行上限本身及上限+1 拒绝，速率精确 |
| 1 STK−1、1 STK、1 STK+1 | 分别拒绝、通过、通过；各用不同地址，内部权重对应原始单位 |
| 无人报名到活动结束 | 全时段 status 正常变化；totalPrincipal/totalWeight/totalPaid/earned 都为0；奖励预算留池 |
| 全部用户在锁仓到期后、发奖结束前提现 | 所有人选30天档，到期后全部提现。提现前记录各自 earned、余额与 totalPaid；最后一次提现后 totalPrincipal=totalWeight=0，STK 本金全额返还、totalPaid 不变，各自 earned 保留，继续推进至 rewardEnd 仍等于原应领；分别 claim 后 earned 为0、实付与原应领一致。剩余未分配预算留池；权重归零后不再允许报名 |
| rewardStart−1、rewardStart、rewardStart+1 | 报名截止前不发奖，起点仍为零；第一秒仅从统一起点累计 |
| rewardEnd 同秒的 claim→withdraw 和 withdraw→claim | 采用两个相同初始化场景比较；用于精确算例时本金、奖励、权重、事件及最终读数等价；提现不依赖奖励转账成功 |
| 发奖结束仍未提现 | 未提现本金与对应权重保留，earned 不再增长；随后提现扣除原权重 |
| 最小预算、三人非整除、频繁/一次结算对照 | 最小预算三名各100 STK/30天，起点+1秒各earned=0，claim NoReward；+4秒首次领取1 wei，同秒再领NoReward。正常预算三人案例每人666,666,666,666,666 wei。按双向误差上界验收 |
| 上限权重 | 最大供应量同一地址或多人分配，乘法和结算正确，所有账本恒等式成立 |
| 无效部署 | 零地址、相同代币、EOA代币地址、无效元数据、精度/供应不符；均 InvalidConfiguration |
| 误转及失败转账 | 注资前、活动中、结束后误转 STK/RWD 不增加权益；STK/RWD 转入/转出分别测试返回false、回滚、不足余额/授权与入账不符；RWD 付款失败时成熟本金仍可独立提现，STK 付款失败时可独立领取，历史账本和事件原子回滚 |
| 错误优先级 | 同时满足多个失败条件时断言表约定的选择，未授权优先、重复质押优先、报名时间优先于暂停 |
| 同秒顺序与全期单人 | 两名到期持有人同秒提现顺序互换，精确案例最终等价；同秒先暂停再质押回滚、先质押再暂停已登记持仓有效；单一365天持有人整个奖励窗口理论获得全预算，实际按精度界验收 |
| 全程暂停与管理员参与 | 无人报名，预算保留；管理员作为普通用户遵循相同 stake/claim/withdraw 规则 |

## 7. 项目交付与版本边界

计划仓库结构：

- README.md：协议概览、架构、操作指南、参数和风险说明。
- src/StakingRewards.sol：资金托管及奖励账本。
- src/：独立固定供应 STK/RWD 测试代币。
- test/StakingRewards.t.sol：功能、时间边界与账本验收。
- foundry.toml：编译及测试配置。

交付顺序：资金托管、单人奖励指数、多人权重、统一起点与四档解锁、权限/事件、账本核对。V1 不包含多期续约、NFT/SBT 加成、多池、自动复投、治理或可升级架构。当前为设计规格，尚无已发布生产部署或已通过审计的声明。

## 8. 版本变更记录

- V1 年度活动：四档为30/90/180/365天；报名提前7天，统一开始发奖及计算锁期，固定365天奖励窗口。
- 预算与速率同步调整，保留显式实收、单活动限制、固定管理员、六类事件、自定义错误、五态及独立暂停位。
- 验收覆盖四档、报名无奖励、统一解锁、期末时间边界、账本恒等式与双向舍入误差；无新增资产类型或复杂运营模块。
- 2026-12-03：终审明确极小/极大预算、状态×操作矩阵、定点舍入、发奖结束后账面权重、部署资产约束及失败回滚。
