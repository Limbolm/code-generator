#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Code Generator — JSON 驱动 Spring Boot 全栈代码生成引擎
.DESCRIPTION
    读取 JSON 配置文件 + 用户提供的 Flyway SQL，通过模板替换生成:
    - Flyway SQL 保存 (mysql 必选, dm 可选)
    - Model 实体类
    - Mapper 接口
    - MyBatis XML (双数据库方言)
    - Service 业务层
    - Controller REST 端点
.PARAMETER ConfigPath
    JSON 配置文件路径
.PARAMETER MysqlSql
    用户提供的 MySQL Flyway SQL (CREATE TABLE 语句)
.PARAMETER DmSql
    用户提供的达梦 Flyway SQL (可选)
.EXAMPLE
    pwsh -File code_generator.ps1 -ConfigPath .code-generator-input.json -MysqlSql "CREATE TABLE ..."
#>

param(
    [Parameter(Mandatory=$true)]
    [string]$ConfigPath,
    [Parameter(Mandatory=$false)]
    [string]$MysqlSql,
    [Parameter(Mandatory=$false)]
    [string]$DmSql
)

$ErrorActionPreference = "Stop"

# ============================================================
# 工具函数
# ============================================================

function ConvertTo-PascalCase([string]$snakeCase) {
    $parts = $snakeCase -split '_'
    ($parts | ForEach-Object {
        if ($_) { $_.Substring(0,1).ToUpper() + $_.Substring(1).ToLower() }
    }) -join ''
}

function ConvertTo-CamelCase([string]$snakeCase) {
    $pascal = ConvertTo-PascalCase $snakeCase
    if ($pascal.Length -gt 0) {
        $pascal.Substring(0,1).ToLower() + $pascal.Substring(1)
    }
}

function New-Directory([string]$path) {
    $dir = Split-Path $path -Parent
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

function Write-File([string]$path, [string]$content) {
    if (Test-Path $path) {
        Write-Warning "Overwriting: $path"
    }
    New-Directory $path
    $utf8Bom = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($path, $content, $utf8Bom)
    Write-Host "  Created: $path"
}

# ============================================================
# JSON 读取 + 变量初始化
# ============================================================

$config = Get-Content $ConfigPath -Raw -Encoding utf8 | ConvertFrom-Json

$Options   = $config.options
$Table     = $config.table
$Module    = $config.module
$Ctrl      = $config.controller
$Apis      = $config.apis

$tableName     = $Table.Name
$tableComment  = $Table.Comment
$pk            = $Table.PrimaryKey
$columns       = $Table.Columns

$allColumns  = @($pk) + $columns
$nonPkColumns = $columns

$moduleName  = $Module.Name.ToString()
$subModule   = $Module.SubModule.ToString()
$basePackage = $Module.BasePackage.ToString()
$baseUrl     = $Ctrl.BaseUrl.ToString()

$author  = $Options.Author.ToString()
$genDm   = [bool]$Options.GenerateDm
$date    = $Options.Date.ToString()

$ClassName      = ConvertTo-PascalCase $tableName
$classNameCamel = $ClassName.Substring(0,1).ToLower() + $ClassName.Substring(1)
$pkName         = $pk.Name
$pkCamel        = ConvertTo-CamelCase $pkName
$pkType         = $pk.Type
$pkColumn       = $pk.ColumnName
$pkPascal       = $pkName.Substring(0,1).ToUpper() + $pkName.Substring(1)

# 包路径 (.NET Concat 绕过 PS5 字符串拼接 bug)
$cgPkg = [string]::Concat($basePackage, '.', $moduleName)
$cgPkgModel      = [string]::Concat($cgPkg, '.', 'model')
$cgPkgMapper     = [string]::Concat($cgPkg, '.', 'mapper')
$cgPkgService    = [string]::Concat($cgPkg, '.', 'service')
$cgPkgController = [string]::Concat($cgPkg, '.', 'controller')

# 文件路径 (相对于项目根目录)
$projectPath    = (Get-Location).Path
$javaBase       = Join-Path $projectPath "src\main\java"
$resourcesBase  = Join-Path $projectPath "src\main\resources"

function Package-To-Path([string]$package, [string]$className) {
    $relative = $package.Replace('.', '\')
    Join-Path $javaBase "$relative\$className.java"
}

$modelPath      = Package-To-Path $cgPkgModel "${ClassName}Model"
$mapperPath     = Package-To-Path $cgPkgMapper "${ClassName}Mapper"
$servicePath    = Package-To-Path $cgPkgService "${ClassName}Service"
$controllerPath = Package-To-Path $cgPkgController "${ClassName}Controller"
$xmlPath        = Join-Path $resourcesBase "mappers\$moduleName\${ClassName}Mapper.xml"

# 函数内使用的包变量已统一使用 $cgPkg* 系列变量，无需单独定义

Write-Host ""
Write-Host "=== Code Generator ===" -ForegroundColor Cyan
Write-Host "  Table:      $tableName"
Write-Host "  ClassName:  $ClassName"
Write-Host "  Module:     $moduleName"
Write-Host "  Author:     $author"
Write-Host "  GenerateDm: $genDm"
Write-Host "  BaseUrl:    $baseUrl"
Write-Host ""

# ============================================================
# Flyway SQL 保存
# ============================================================

function Save-FlywaySql {
    $now = Get-Date -Format "yyyyMMddHHmm"
    $version = "V7.2.1.${now}"

    if ($MysqlSql) {
        $mysqlFile = "db\migration\mysql\${version}__create_table_${tableName}.sql"
        $mysqlSqlPath = Join-Path $resourcesBase $mysqlFile
        Write-File $mysqlSqlPath $MysqlSql
    }

    if ($DmSql -and $genDm) {
        $dmFile = "db\migration\dm\${version}__create_table_${tableName}.sql"
        $dmPath = Join-Path $resourcesBase $dmFile
        Write-File $dmPath $DmSql
    }
}

# ============================================================
# Model 生成
# ============================================================

function New-Model {
    $fieldsSection = ""
    $constructParams = ""
    $constructBody = ""

    $first = $true
    foreach ($col in $allColumns) {
        $cName = $col.Name
        $cType = $col.Type
        $comment = $col.Comment
        $jsonAnnotation = if ($cType -eq "Long") {
            "`n    @JsonFormat(shape = JsonFormat.Shape.STRING)"
        } else { "" }

        $fieldsSection += @"

    /** $comment */
    @Schema(description = "$comment")$jsonAnnotation
    private $cType $cName;

"@
        if (-not $first) { $constructParams += ", " }; $first = $false
        $constructParams += "$cType $cName"
        $constructBody += "`n        this.$cName = $cName;"
    }

    $gettersSetters = ""
    foreach ($col in $allColumns) {
        $cName   = $col.Name
        $cType   = $col.Type
        $pascal  = $cName.Substring(0,1).ToUpper() + $cName.Substring(1)
        $gettersSetters += @"

    public $cType get${pascal}() {
        return $cName;
    }

    public ${ClassName}Model set${pascal}($cType $cName) {
        this.$cName = $cName;
        return this;
    }
"@
    }

    $content = @"
package $cgPkgModel;

import java.io.Serializable;
import com.fasterxml.jackson.annotation.JsonFormat;
import org.apache.commons.lang3.builder.ToStringBuilder;
import org.apache.commons.lang3.builder.ToStringStyle;
import io.swagger.v3.oas.annotations.media.Schema;

/**
 * $tableName
 * <pre>
 *     ${date} — 自动生成代码
 *     $tableComment
 * </pre>
 */
@Schema(description = "${ClassName}Model")
public class ${ClassName}Model implements Serializable {
    private static final long serialVersionUID = 1L;
$fieldsSection
    public ${ClassName}Model() {
    }

    public ${ClassName}Model($constructParams) {$constructBody
    }
$gettersSetters
    public String toString() {
        return ToStringBuilder.reflectionToString(this, ToStringStyle.SHORT_PREFIX_STYLE);
    }
}
"@
    Write-File $modelPath $content
}

# ============================================================
# Mapper 生成
# ============================================================

function New-Mapper {
    $content = @"
package $cgPkgMapper;

import ${cgPkgModel}.${ClassName}Model;
import java.util.List;

/**
 * ${tableName} 表的操作接口
 *
 * @author $author $date
 */
public interface ${ClassName}Mapper {

    /**
     * 保存数据
     * @param model — ${ClassName}Model对象
     */
    void insert(${ClassName}Model model);

    /**
     * 修改数据，以主键更新
     * @param model — 要更新的数据
     * @return 更新的行数
     */
    Integer update(${ClassName}Model model);

    /**
     * 判断修改数据，以主键更新
     * @param model — 要更新的数据
     * @return 更新的行数
     */
    Integer updateSelective(${ClassName}Model model);

    /**
     * 批量判断修改数据，以主键更新
     * @param model — 要更新的数据
     * @return 更新的行数
     */
    Integer batchUpdateSelective(List<${ClassName}Model> model);

    /**
     * 批量新增或判断修改数据，以主键更新
     * @param model — 要更新的数据
     * @return 更新的行数
     */
    Integer batchInsertOrUpdate(List<${ClassName}Model> model);

    /**
     * 根据主键新增或修改数据，以主键更新
     * @param model — 要更新的数据
     * @return 更新的行数
     */
    Integer insertOrUpdate(${ClassName}Model model);

    /**
     * 查询所有数据
     * @return
     */
    List<${ClassName}Model> selectAll();

    /**
     * 根据主键查询
     * @param $pkCamel — 主键
     * @return
     */
    ${ClassName}Model selectByPrimaryKey($pkType $pkCamel);
}
"@
    Write-File $mapperPath $content
}

# ============================================================
# MyBatis XML 生成
# ============================================================

function New-MyBatisXml {
    $modelType = "${cgPkgModel}.${ClassName}Model"

    # 所有列名/字段
    $allColNames  = ($allColumns | ForEach-Object { $_.ColumnName }) -join ','
    $allFields    = ($allColumns | ForEach-Object { "#{$($_.Name)}" }) -join ','

    # SELECT 列 (column as camelCase)
    $selectCols = ($allColumns | ForEach-Object { "$($_.ColumnName) as $($_.Name)" }) -join ','

    # UPDATE SET (全字段)
    $updateSet = ($nonPkColumns | ForEach-Object { "$($_.ColumnName)=#{$($_.Name)}" }) -join ','

    # updateSelective 的 <if test> 块
    $selectiveIfs = ""
    foreach ($col in $nonPkColumns) {
        $selectiveIfs += @"
            <if test="$($col.Name) != null">
                $($col.ColumnName)=#{$($col.Name)},
            </if>

"@
    }

    # batchUpdateSelective 的 <if test> 块
    $batchSelectiveIfs = ""
    foreach ($col in $nonPkColumns) {
        $batchSelectiveIfs += @"
                <if test=" item.$($col.Name) != null">
                    $($col.ColumnName)=#{item.$($col.Name)},
                </if>

"@
    }

    # INSERT VALUES (批量 foreach 中的一行)
    $batchInsertRow = ($allColumns | ForEach-Object { "#{item.$($_.Name)}" }) -join ','

    # ON DUPLICATE KEY UPDATE
    $onDuplicate = ($nonPkColumns | ForEach-Object { "$($_.ColumnName)=values($($_.ColumnName))" }) -join ','

    # MERGE INTO 组件
    $mergeInsertCols = ($allColumns | ForEach-Object { $_.ColumnName }) -join ','
    $mergeInsertVals = ($allColumns | ForEach-Object { "T2.$($_.ColumnName)" }) -join ','
    $mergeSet = ($nonPkColumns | ForEach-Object { "T1.$($_.ColumnName)=T2.$($_.ColumnName)" }) -join ','
    $mergeSelect = ($allColumns | ForEach-Object { "#{$($_.Name)} $($_.ColumnName)" }) -join ','
    $mergeBatchSelect = ($allColumns | ForEach-Object { "#{item.$($_.Name)} $($_.ColumnName)" }) -join ','

    # dm SQL 块
    $dmInsertOrUpdate = ""
    $dmBatchInsertOrUpdate = ""
    if ($genDm) {
        $dmInsertOrUpdate = @"

    <!-- 新增或更新 (达梦) -->
    <insert id="insertOrUpdate" parameterType="${modelType}" useGeneratedKeys="true" keyProperty="id" databaseId="dm">
        MERGE INTO $tableName T1 USING ( SELECT
            $mergeSelect FROM dual
        ) T2 ON (T1.$($pk.ColumnName) = T2.$($pk.ColumnName))
        WHEN NOT MATCHED THEN INSERT(
            $mergeInsertCols
        ) VALUES (
            $mergeInsertVals
        ) WHEN MATCHED THEN UPDATE
        SET $mergeSet
    </insert>
"@
        $dmBatchInsertOrUpdate = @"

    <!-- 批量新增或更新 (达梦) -->
    <insert id="batchInsertOrUpdate" parameterType="java.util.List" useGeneratedKeys="true" keyProperty="id" databaseId="dm">
        MERGE INTO $tableName T1 USING (
        <foreach collection="list"  item="item" index="index" separator="UNION ALL">
            SELECT
            $mergeBatchSelect FROM dual
        </foreach>
        ) T2 ON (T1.$($pk.ColumnName) = T2.$($pk.ColumnName))
        WHEN NOT MATCHED THEN INSERT(
            $mergeInsertCols
        ) VALUES (
            $mergeInsertVals
        ) WHEN MATCHED THEN UPDATE
        SET $mergeSet
    </insert>
"@
    }

    $content = @"
<?xml version="1.0" encoding="UTF-8" ?>
<!DOCTYPE mapper
  PUBLIC "-//mybatis.org//DTD Mapper 3.0//EN"
  "http://mybatis.org/dtd/mybatis-3-mapper.dtd">
<mapper namespace="${cgPkgMapper}.${ClassName}Mapper">

    <!-- 新增 -->
    <insert id="insert" parameterType="${modelType}" useGeneratedKeys="false" keyProperty="$pkColumn">
        insert into $tableName ($allColNames) values ($allFields)
    </insert>

    <!-- 更新 -->
    <update id="update" parameterType="${modelType}">
        update $tableName set $updateSet where $($pk.ColumnName)=#{$($pk.Name)}
    </update>

    <!-- 判断更新 -->
    <update id="updateSelective" parameterType="${modelType}">
        update $tableName
        <set>
$selectiveIfs
        </set>
        where $($pk.ColumnName)=#{$($pk.Name)}
    </update>

    <!-- 批量判断更新 -->
    <update id="batchUpdateSelective" parameterType="java.util.List">
        <foreach collection="list" item="item" index="index" open="" close="" separator=";">
            update $tableName
            <set>
$batchSelectiveIfs
            </set>
            where $($pk.ColumnName)=#{item.$($pk.Name)}
        </foreach>
    </update>

    <!-- 查询所有 -->
    <select id="selectAll" resultType="${modelType}">
        SELECT $selectCols FROM $tableName
    </select>

    <!-- 根据主键查询 -->
    <select id="selectByPrimaryKey" resultType="${modelType}">
        SELECT $selectCols FROM $tableName
        where $($pk.ColumnName) = #{$pkCamel}
    </select>

    <!-- 新增或更新 (MySQL) -->
    <insert id="insertOrUpdate" parameterType="${modelType}" useGeneratedKeys="true" keyProperty="id">
        insert into $tableName (
            $allColNames
        ) values (
            $allFields
        )
        on duplicate key update
            $onDuplicate
    </insert>

    <!-- 批量新增或更新 (MySQL) -->
    <insert id="batchInsertOrUpdate" parameterType="java.util.List" useGeneratedKeys="true" keyProperty="id">
        insert into $tableName (
            $allColNames
        ) values
        <foreach collection="list"  item="item" index="index" separator=",">
            (
            $batchInsertRow
            )
        </foreach>
        on duplicate key update
            $onDuplicate
    </insert>
$dmInsertOrUpdate
$dmBatchInsertOrUpdate
</mapper>
"@
    Write-File $xmlPath $content
}

# ============================================================
# Service 生成
# ============================================================

function New-Service {
    $content = @"
package $cgPkgService;

import com.shsnc.base.util.IdGenerator;
import org.apache.commons.collections4.CollectionUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;
import org.springframework.beans.factory.annotation.Autowired;
import ${cgPkgModel}.${ClassName}Model;
import ${cgPkgMapper}.${ClassName}Mapper;
import java.util.List;

/**
 * ${tableComment}
 *
 * @author $author $date
 */
@Service
public class ${ClassName}Service {

    private static final Logger logger = LoggerFactory.getLogger(${ClassName}Service.class);

    @Autowired
    private ${ClassName}Mapper ${classNameCamel}Mapper;

    /**
     * 保存数据，数据未做检测直接入库
     * @param model
     */
    public void insert(${ClassName}Model model) {
        model.set${pkPascal}(IdGenerator.nextId());
        this.${classNameCamel}Mapper.insert(model);
    }

    /**
     * 根据主键ID更新数据
     * @param model
     * @return
     */
    public Integer update(${ClassName}Model model) {
        return this.${classNameCamel}Mapper.update(model);
    }

    /**
     * 根据主键ID判断更新数据
     * @param model
     * @return
     */
    public Integer updateSelective(${ClassName}Model model) {
        return this.${classNameCamel}Mapper.updateSelective(model);
    }

    /**
     * 根据主键ID判断批量更新数据
     * @param models
     * @return
     */
    public Integer batchUpdateSelective(List<${ClassName}Model> models) {
        return this.${classNameCamel}Mapper.batchUpdateSelective(models);
    }

    /**
     * 根据主键新增或更新数据
     * @param model
     * @return
     */
    public Integer insertOrUpdate(${ClassName}Model model) {
        if (null == model.get${pkPascal}()) {
            model.set${pkPascal}(IdGenerator.nextId());
        }
        return this.${classNameCamel}Mapper.insertOrUpdate(model);
    }

    /**
     * 批量根据主键新增或更新数据
     * @param models
     * @return
     */
    public Integer batchInsertOrUpdate(List<${ClassName}Model> models) {
        if (CollectionUtils.isEmpty(models)) {
            return 0;
        }
        for (${ClassName}Model model : models) {
            if (null == model.get${pkPascal}()) {
                model.set${pkPascal}(IdGenerator.nextId());
            }
        }
        return this.${classNameCamel}Mapper.batchInsertOrUpdate(models);
    }

    /**
     * 查询所有数据
     * @return
     */
    public List<${ClassName}Model> selectAll() {
        return this.${classNameCamel}Mapper.selectAll();
    }

    /**
     * 根据主键查询
     * @param $pkCamel
     * @return
     */
    public ${ClassName}Model selectByPrimaryKey($pkType $pkCamel) {
        return this.${classNameCamel}Mapper.selectByPrimaryKey($pkCamel);
    }
}
"@
    Write-File $servicePath $content
}

# ============================================================
# Controller 生成
# ============================================================

function New-Controller {
    $imports = ""
    $methods = ""
    $classNameUpper = $ClassName.ToUpper()

    foreach ($api in $Apis) {
        $path    = $api.Path
        $summary = $api.Summary
        $methodName = $path.TrimStart('/')

        if ($path -match "/save|/insert|/add") {
            $methods += @"

    @PostMapping("$path")
    @Operation(summary = "$summary")
    @Authentication("SNC_WORK_BENCH_${classNameUpper}_SAVE")
    public void $methodName(${ClassName}Model model) throws BaseException {
        ${classNameCamel}Service.insert(model);
    }
"@
        }
        elseif ($path -match "/update|/edit") {
            $methods += @"

    @PostMapping("$path")
    @Operation(summary = "$summary")
    @Authentication("SNC_WORK_BENCH_${classNameUpper}_UPDATE")
    public void $methodName(${ClassName}Model model) throws BaseException {
        ${classNameCamel}Service.updateSelective(model);
    }
"@
        }
        elseif ($path -match "/queryPage|/query_page|/page") {
            $imports += "`nimport com.shsnc.base.util.sql.Pagination;`nimport com.shsnc.base.util.sql.QueryData;"
            $methods += @"

    @PostMapping("$path")
    @Operation(summary = "$summary")
    @Authentication("SNC_WORK_BENCH_${classNameUpper}_QUERY")
    public QueryData<${ClassName}Model> $methodName(${ClassName}Model condition, Pagination pagination) throws BaseException {
        return ${classNameCamel}Service.selectAll();
    }
"@
        }
        elseif ($path -match "/delete|/remove") {
            $methods += @"

    @PostMapping("$path")
    @Operation(summary = "$summary")
    @Authentication("SNC_WORK_BENCH_${classNameUpper}_DELETE")
    public void $methodName($pkType $pkCamel) throws BaseException {
        // TODO: 实现删除逻辑
    }
"@
        }
        elseif ($path -match "/getById|/get_by_id|/detail|/query|/get") {
            $methods += @"

    @PostMapping("$path")
    @Operation(summary = "$summary")
    @Authentication("SNC_WORK_BENCH_${classNameUpper}_QUERY")
    public ${ClassName}Model $methodName($pkType $pkCamel) throws BaseException {
        return ${classNameCamel}Service.selectByPrimaryKey($pkCamel);
    }
"@
        }
        else {
            $methods += @"

    @PostMapping("$path")
    @Operation(summary = "$summary")
    @Authentication("SNC_WORK_BENCH_${classNameUpper}_QUERY")
    public Object $methodName(${ClassName}Model condition) throws BaseException {
        return ${classNameCamel}Service.selectAll();
    }
"@
        }
    }

    $content = @"
package $cgPkgController;

import ${cgPkgModel}.${ClassName}Model;
import com.shsnc.api.core.annotation.Authentication;
import com.shsnc.api.core.annotation.EnableAutoResolve;
import com.shsnc.api.core.annotation.LoginRequired;
import com.shsnc.base.util.config.BaseException;$imports
import io.swagger.v3.oas.annotations.Operation;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@EnableAutoResolve
@LoginRequired
@RequestMapping("$baseUrl")
public class ${ClassName}Controller {

    @Autowired
    private ${ClassName}Service ${classNameCamel}Service;
$methods
}
"@
    Write-File $controllerPath $content
}

# ============================================================
# 主执行
# ============================================================

Write-Host "Generating files..." -ForegroundColor Cyan
Write-Host ""

Save-FlywaySql
New-Model
New-Mapper
New-MyBatisXml
New-Service
New-Controller

Write-Host ""
Write-Host "=== Generation Complete ===" -ForegroundColor Green
Write-Host ""

# 输出 JSON 报告供 skill.md 使用
$genFiles = @()
if ($MysqlSql) { $genFiles += @{ layer = "Flyway SQL (mysql)"; path = "$resourcesBase\db\migration\mysql" } }
if ($DmSql -and $genDm) { $genFiles += @{ layer = "Flyway SQL (dm)"; path = "$resourcesBase\db\migration\dm" } }
$genFiles += @{ layer = "Model";       path = $modelPath }
$genFiles += @{ layer = "Mapper";      path = $mapperPath }
$genFiles += @{ layer = "MyBatis XML"; path = $xmlPath }
$genFiles += @{ layer = "Service";     path = $servicePath }
$genFiles += @{ layer = "Controller";  path = $controllerPath }

$report = [ordered]@{
    generatedFiles = $genFiles
    controller = @{
        baseUrl   = $baseUrl
        className = "${ClassName}Controller"
        modelName = "${ClassName}Model"
    }
    apis = $Apis
    table = @{
        name      = $tableName
        columns   = $allColumns | ForEach-Object { @{ name = $_.Name; type = $_.Type; comment = $_.Comment } }
        primaryKey = @{ name = $pkName; type = $pkType }
    }
}
$report | ConvertTo-Json -Depth 6 | Out-File -FilePath ".code-generator-report.json" -Encoding utf8
Write-Host "Report: .code-generator-report.json"
