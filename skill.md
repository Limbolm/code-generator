---
name: code-generator
description: 代码生成器 — 根据自然语言描述生成 Spring Boot 全栈代码（Flyway/Model/Mapper/MyBatis XML/Service/Controller），自动填入 .api-debug.json。
---

# Code Generator Skill

## 概述

根据用户自然语言描述，自动生成 Java Spring Boot 全栈代码。生成完成后将接口参数自动填入 `.api-debug.json`，可无缝衔接 api-debug 进行调试。

## 触发条件

- 用户说"生成接口"、"帮我生成代码"、"创建接口"
- 用户描述接口需求并给出 Flyway SQL

## 前置条件

1. PowerShell 7 (`pwsh`) 已安装
2. 脚本路径: `~/.claude/skills/code-generator/code_generator.ps1`
3. 项目根目录存在或将要创建 `.api-debug.json`

## 执行策略

根据用户提供的 Flyway SQL 文件数量决定执行方式：

| Flyway 数量 | 执行策略 | 说明 |
|------------|---------|------|
| 1 份 | Inline | 在当前会话直接执行所有任务 |
| 多份 | Subagent-Driven | 每个表起独立子代理并行生成，两阶段审查 |

## 工作流

### 阶段 1: 收集信息

解析用户描述 + 提供的 Flyway SQL，提取以下信息：

- **表名** — 从 CREATE TABLE 语句或用户描述提取
- **表注释** — 从 SQL comment 或用户描述提取
- **主键** — 从 PRIMARY KEY 约束提取
- **字段列表** — 从列定义提取: 列名、类型、注释、是否 nullable
- **模块名** — 用户指定或根据表名/对话上下文推断
- **Base URL** — 用户指定或根据表名推导（如 `fault_progress_notice_record` → `/bench/faultProgressNotice`）
- **要生成的接口方法** — 用户描述

不明确的信息通过 AskUserQuestion 逐一确认（每次一个）。

### 阶段 2: GUI 选项面板

确认以下选项：

**是否生成达梦 SQL？** — 是/否（默认否）

**选择接口方法**（多选）：
- 新增
- 修改
- 分页查询
- 删除
- 详情查询(主键查询)

**作者名** — 默认从 `git config user.name` 读取

### 阶段 3: 组装 JSON 配置

根据以上信息组装 JSON：

```json
{
  "options": {
    "author": "limbo",
    "generateDm": false,
    "date": "2026-05-22"
  },
  "table": {
    "name": "fault_progress_notice_record",
    "comment": "故障进度更新通知记录",
    "primaryKey": {"name": "id", "type": "Long", "columnName": "id", "autoIncrement": true},
    "columns": [
      {"name": "faultId", "type": "Long", "columnName": "fault_id", "comment": "故障id", "nullable": true},
      {"name": "faultName", "type": "String", "columnName": "fault_name", "comment": "故障名称", "nullable": false}
    ]
  },
  "module": {
    "name": "fault",
    "subModule": "",
    "basePackage": "com.shsnc.aiops.module"
  },
  "controller": {
    "baseUrl": "/bench/faultProgressNotice"
  },
  "apis": [
    {"method": "POST", "path": "/save", "summary": "新增通知记录"},
    {"method": "POST", "path": "/queryPage", "summary": "分页查询通知记录"}
  ]
}
```

JSON 写入项目根目录的 `.code-generator-input.json`。

### 阶段 4: 执行 PowerShell 脚本

```bash
cd <project_path>
pwsh -File ~/.claude/skills/code-generator/code_generator.ps1 \
  -ConfigPath .code-generator-input.json \
  -MysqlSql "<用户提供的 MySQL Flyway SQL>"
```

- `-MysqlSql` 必传，内容为用户贴出的完整 CREATE TABLE 语句
- 如果阶段 2 选择了达梦，也传入 `-DmSql "<达梦 SQL>"`

脚本输出每个生成的文件路径和一份 `.code-generator-report.json`。

### 阶段 5: 填充 .api-debug.json

1. 读取 `.code-generator-report.json` 获取 Controller 信息
2. 读取 `.api-debug.json` 获取现有 `snc-token`
3. 对每个接口构造 API 配置并追加到 `apis` 数组

```json
{
  "url": "http://localhost:10311/snc-aiops{baseUrl}{path}",
  "method": "POST",
  "headers": {
    "snc-token": "<复用现有 token>",
    "Content-Type": "application/json"
  },
  "body": { /* 从 Model 字段自动构造示例请求体 */ },
  "fileFields": {}
}
```

- token 从已有的 `apis[0].headers["snc-token"]` 复用
- body 值按类型生成占位：Long→1, String→"示例", Integer→1

### 阶段 6: 询问是否启动调试

"代码已生成并填入 .api-debug.json，是否立即启动 api-debug 调试？"

如果用户确认，触发 api-debug skill。

## 类型映射

| SQL 类型 | Java 类型 |
|----------|----------|
| bigint | Long |
| varchar/char/text/longtext | String |
| int/tinyint/smallint | Integer |
| datetime/timestamp | Long |
| decimal/double/float | BigDecimal |
| bit/boolean | Boolean |
| json | String |

## 字段名转换

- DB列名 (snake_case) → Java字段名 (camelCase): `fault_name` → `faultName`
- 表名 (snake_case) → 类名 (PascalCase): `fault_progress_notice_record` → `FaultProgressNoticeRecord`

## 注意事项

- 生成的临时文件 `.code-generator-input.json` 和 `.code-generator-report.json` 在调试启动后可删除
- 如果目标 Java 文件已存在，脚本会覆盖（覆盖前打印警告）
- 如果 `.api-debug.json` 不存在，跳过自动填充步骤
