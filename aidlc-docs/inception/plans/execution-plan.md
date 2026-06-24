# 执行计划 · 方案A IDC 订阅变更执行脚本

## 详细分析

### 改动范围（Brownfield）
- **类型**：Brownfield，在既有 `scim_cli.py` 之上做小增强 + 新增独立脚本目录
- **主要改动**：
  - 既有 `scim_cli.py` 增加两条命令的 `--by-id` 选项
  - 新增 `cost-opt/` 目录（4 个 shell 脚本 + 1 个 JSON 配置）
- **关联组件**：复用 `aws_idc_scim` 库（不改）、复用 `scim_cli.py` 的 `group export` / `group list`（不改）

### 变更影响评估
- **用户面变更**：否（运维侧脚本）
- **结构变更**：否（不改 IDC 数据模型，仅改组成员关系）
- **数据模型变更**：否
- **API 变更**：是（仅本地 CLI 新增 `--by-id` 开关，向后兼容）
- **NFR 影响**：可靠性提升（重试 + 审计日志 + 强制快照）

### 风险评估
- **风险等级**：Low / Medium
- **回滚复杂度**：Easy（脚本只做 add/remove 组成员；遇异常可凭快照对比恢复）
- **测试复杂度**：Moderate（依赖 IDC 环境；可在小批量样本上端到端验证）

## 工作流可视化

```mermaid
flowchart TD
    Start(["User Request"])

    subgraph INCEPTION["🔵 INCEPTION PHASE"]
        WD["Workspace Detection<br/><b>COMPLETED</b>"]
        RA["Requirements Analysis<br/><b>COMPLETED</b>"]
        US["User Stories<br/><b>SKIP</b>"]
        WP["Workflow Planning<br/><b>EXECUTE</b>"]
        AD["Application Design<br/><b>SKIP</b>"]
        UP["Units Planning<br/><b>SKIP</b>"]
        UG["Units Generation<br/><b>SKIP</b>"]
    end

    subgraph CONSTRUCTION["🟢 CONSTRUCTION PHASE"]
        FD["Functional Design<br/><b>SKIP</b>"]
        NFRA["NFR Requirements<br/><b>SKIP</b>"]
        NFRD["NFR Design<br/><b>SKIP</b>"]
        ID["Infrastructure Design<br/><b>SKIP</b>"]
        CP["Code Planning<br/><b>EXECUTE</b>"]
        CG["Code Generation<br/><b>EXECUTE</b>"]
        BT["Build and Test<br/><b>EXECUTE</b>"]
    end

    subgraph OPERATIONS["🟡 OPERATIONS PHASE"]
        OPS["Operations<br/><b>PLACEHOLDER</b>"]
    end

    Start --> WD --> RA --> WP --> CP --> CG --> BT --> End(["Complete"])

    style WD fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
    style RA fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
    style WP fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
    style CP fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
    style CG fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
    style BT fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
    style US fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style AD fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style UP fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style UG fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style FD fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style NFRA fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style NFRD fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style ID fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style OPS fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
    style Start fill:#CE93D8,stroke:#6A1B9A,stroke-width:3px,color:#000
    style End fill:#CE93D8,stroke:#6A1B9A,stroke-width:3px,color:#000
    style INCEPTION fill:#BBDEFB,stroke:#1565C0,stroke-width:3px,color:#000
    style CONSTRUCTION fill:#C8E6C9,stroke:#2E7D32,stroke-width:3px,color:#000
    style OPERATIONS fill:#FFF59D,stroke:#F57F17,stroke-width:3px,color:#000
    linkStyle default stroke:#333,stroke-width:2px
```

## 阶段执行决策

### 🔵 INCEPTION PHASE
- [x] Workspace Detection — **COMPLETED**
- [x] Requirements Analysis — **COMPLETED**（含逆向工程结论）
- [ ] User Stories — **SKIP**：内部运维脚本，无多用户角色或 UX 关切
- [x] Workflow Planning — **EXECUTE**（当前）
- [ ] Application Design — **SKIP**：无新组件/服务，仅在既有 CLI 之上叠 4 个脚本
- [ ] Units Planning / Units Generation — **SKIP**：项目体量小（5 个文件），无须 units 拆分

### 🟢 CONSTRUCTION PHASE
- [ ] Functional Design — **SKIP**：业务逻辑已在 requirements.md 充分描述（三脚本 + tiers.json）
- [ ] NFR Requirements — **SKIP**：唯一可靠性要求（重试 + 日志 + 快照）已写入需求并锁为不变量
- [ ] NFR Design — **SKIP**
- [ ] Infrastructure Design — **SKIP**：无基础设施变更（脚本本地执行；SCIM endpoint 复用已有配置）
- [ ] Code Planning — **EXECUTE**：列出文件骨架与函数级实现要点
- [ ] Code Generation — **EXECUTE**：实现 5 个文件 + CLI `--by-id` 小增强
- [ ] Build and Test — **EXECUTE**：用 `--dry-run` / 小样本端到端验证；现有 CLI 测试不破坏

### 🟡 OPERATIONS PHASE
- [ ] Operations — **PLACEHOLDER**

## 成功标准

- 三个脚本可独立运行，调用现有 `scim_cli.py` 完成铺底 / 加组 / 清空高级组
- 每个原子操作有一条 journal JSONL 记录，含 `success/skipped/failed`；failed 行含 `httpStatus`/`exceptionRequestId`/`error`
- 每个流程结束 100% 产出 `snapshots/<flow>_<ts>.csv`
- 失败操作至少自动重试 1 次（默认 2 次，指数退避）
- 加组幂等：重复执行不产生重复变更或错误
- CLI 增加 `--by-id` 后，既有 `add-member`/`remove-member` 旧用法仍能用（向后兼容）

## 预估工作量

- CLI `--by-id` 增强：~30 行（scim_cli.py 参数 + 跳过 find_* 直接传 ID）
- `lib_journal.sh`：~80 行（jq 写 JSONL、bash 重试封装、汇总）
- `seed_baseline.sh`：~50 行
- `append_upgrades.sh`：~70 行
- `clear_high_tiers.sh`：~60 行
- `tiers.json`：~10 行
- 端到端测试 + 文档：~半天

**总估**：1 个工作日左右。
