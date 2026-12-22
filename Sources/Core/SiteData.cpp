// C++17。只处理用户选定且已停止的 Islet 环境。保持与两个引擎的数据库
// 模式解耦，不查询 Cookie 名称、明文值或加密值，也不接触系统钥匙串。
#include "IsletCore.h"
#include <sqlite3.h>
#include <cstring>
#include <memory>

namespace {
using Database = std::unique_ptr<sqlite3, decltype(&sqlite3_close_v2)>;
using Statement = std::unique_ptr<sqlite3_stmt, decltype(&sqlite3_finalize)>;

// 独立只读连接避免刷新列表触发写入。写连接也不设置 CREATE，
// 从未启动的环境不会被创建一个缺少浏览器元数据的空数据库。
Database openDatabase(const char *path, bool writable) {
    sqlite3 *raw = nullptr;
    const int flags = SQLITE_OPEN_NOFOLLOW | (writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY);
    const int rc = sqlite3_open_v2(path, &raw, flags, nullptr);
    Database db(raw, sqlite3_close_v2);
    if (rc != SQLITE_OK) return Database(nullptr, sqlite3_close_v2);
    sqlite3_busy_timeout(raw, 500);
    sqlite3_limit(raw, SQLITE_LIMIT_LENGTH, 1024 * 1024);
    // 恢复的档案可能包含意料外的 schema。禁用自定义触发器和视图，
    // 这样删除动作只作用于硬编码的 Cookie 表，不执行文件中夹带的逻辑。
    sqlite3_db_config(raw, SQLITE_DBCONFIG_DEFENSIVE, 1, nullptr);
    sqlite3_db_config(raw, SQLITE_DBCONFIG_TRUSTED_SCHEMA, 0, nullptr);
    sqlite3_db_config(raw, SQLITE_DBCONFIG_ENABLE_TRIGGER, 0, nullptr);
    sqlite3_db_config(raw, SQLITE_DBCONFIG_ENABLE_VIEW, 0, nullptr);
    // 不允许导入的数据库通过级联外键改动其他表。
    sqlite3_db_config(raw, SQLITE_DBCONFIG_ENABLE_FKEY, 0, nullptr);
    return db;
}

Statement prepare(sqlite3 *db, const char *sql) {
    sqlite3_stmt *raw = nullptr;
    if (sqlite3_prepare_v2(db, sql, -1, &raw, nullptr) != SQLITE_OK)
        return Statement(nullptr, sqlite3_finalize);
    return Statement(raw, sqlite3_finalize);
}
}  // namespace

int32_t ISVisitSites(const char *path, bool gecko, void *context, ISSiteVisitor visitor) {
    auto db = openDatabase(path, false);
    if (!db || !visitor) return SQLITE_CANTOPEN;
    // 保留前导点和完整主机名，不把父域、子域或者名称相似的站点合并。
    auto query = prepare(db.get(), gecko ?
        "SELECT host,count(*),sum(isSecure!=0),sum(isHttpOnly!=0) FROM moz_cookies GROUP BY host COLLATE BINARY ORDER BY host LIMIT 50001" :
        "SELECT host_key,count(*),sum(is_secure!=0),sum(is_httponly!=0) FROM cookies GROUP BY host_key COLLATE BINARY ORDER BY host_key LIMIT 50001");
    if (!query) return SQLITE_SCHEMA;
    int count = 0;
    while (true) {
        const int step = sqlite3_step(query.get());
        if (step == SQLITE_DONE) return SQLITE_OK;
        if (step != SQLITE_ROW) return step;
        const auto host = reinterpret_cast<const char *>(sqlite3_column_text(query.get(), 0));
        if (++count > 50000 || !host || !*host || std::strlen(host) > 1024 ||
            static_cast<int>(std::strlen(host)) != sqlite3_column_bytes(query.get(), 0)) return SQLITE_TOOBIG;
        visitor(context, host, sqlite3_column_int64(query.get(), 1), sqlite3_column_int64(query.get(), 2),
                sqlite3_column_int64(query.get(), 3));
    }
}

// C++17。选中的域全部位于同一个环境。将核对和清除放入同一个事务，
// 任何一个域的统计发生变化时整批回滚，不让用户面对部分清除的状态。
int32_t ISClearSites(const char *path, bool gecko, const ISSiteRemoval *sites, int32_t count) {
    if (!sites || count < 1 || count > 100) return SQLITE_MISUSE;
    auto db = openDatabase(path, true);
    if (!db) return SQLITE_CANTOPEN;
    if (sqlite3_exec(db.get(), "BEGIN IMMEDIATE", nullptr, nullptr, nullptr) != SQLITE_OK)
        return SQLITE_BUSY;
    // 复用预编译语句，绑定完整主机名。保留前导点，不做 LIKE、通配或后缀匹配。
    // 事务内不查询值，删除后即使同一批出现重复域也会因行数不符而撤销。
    auto check = prepare(db.get(), gecko ?
        "SELECT count(*),sum(isSecure!=0),sum(isHttpOnly!=0) FROM moz_cookies WHERE host COLLATE BINARY = ?1" :
        "SELECT count(*),sum(is_secure!=0),sum(is_httponly!=0) FROM cookies WHERE host_key COLLATE BINARY = ?1");
    auto remove = prepare(db.get(), gecko ?
        "DELETE FROM moz_cookies WHERE host COLLATE BINARY = ?1" :
        "DELETE FROM cookies WHERE host_key COLLATE BINARY = ?1");
    if (!check || !remove) return SQLITE_SCHEMA;
    for (int32_t i = 0; i < count; ++i) {
        const auto &site = sites[i];
        if (!site.host || !*site.host || std::strlen(site.host) > 1024 || site.total < 1)
            return SQLITE_MISUSE;
        if (sqlite3_bind_text(check.get(), 1, site.host, -1, SQLITE_TRANSIENT) != SQLITE_OK ||
            sqlite3_bind_text(remove.get(), 1, site.host, -1, SQLITE_TRANSIENT) != SQLITE_OK)
            return SQLITE_ERROR;
        if (sqlite3_step(check.get()) != SQLITE_ROW ||
            sqlite3_column_int64(check.get(), 0) != site.total ||
            sqlite3_column_int64(check.get(), 1) != site.secure ||
            sqlite3_column_int64(check.get(), 2) != site.httpOnly ||
            sqlite3_reset(check.get()) != SQLITE_OK)
            return SQLITE_ABORT;
        if (sqlite3_step(remove.get()) != SQLITE_DONE || sqlite3_changes64(db.get()) != site.total ||
            sqlite3_reset(remove.get()) != SQLITE_OK)
            return SQLITE_ABORT;
    }
    // 所有提前返回都会先析构语句再关闭连接，SQLite 自动撤销未提交事务。
    return sqlite3_exec(db.get(), "COMMIT", nullptr, nullptr, nullptr);
}
