# SQLite 只读访问（Windows 自带 winsqlite3.dll，无需额外依赖）
$ErrorActionPreference = 'Stop'

if (-not ('WinSqlite' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class WinSqlite
{
    private const string Dll = "winsqlite3.dll";
    public const int SQLITE_OK = 0;
    public const int SQLITE_ROW = 100;
    public const int SQLITE_DONE = 101;
    public const int SQLITE_OPEN_READONLY = 1;

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_open_v2(byte[] filename, out IntPtr db, int flags, IntPtr vfs);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_close(IntPtr db);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr sqlite3_errmsg(IntPtr db);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int nByte, out IntPtr stmt, IntPtr tail);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_step(IntPtr stmt);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_finalize(IntPtr stmt);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_column_count(IntPtr stmt);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr sqlite3_column_name(IntPtr stmt, int i);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_column_type(IntPtr stmt, int i);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern long sqlite3_column_int64(IntPtr stmt, int i);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern double sqlite3_column_double(IntPtr stmt, int i);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr sqlite3_column_text(IntPtr stmt, int i);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_column_bytes(IntPtr stmt, int i);

    private static string Err(IntPtr db)
    {
        IntPtr p = sqlite3_errmsg(db);
        return p == IntPtr.Zero ? "unknown" : Marshal.PtrToStringAnsi(p);
    }

    public static IntPtr Open(string path)
    {
        byte[] p = Encoding.UTF8.GetBytes(path + "\0");
        IntPtr db;
        int rc = sqlite3_open_v2(p, out db, SQLITE_OPEN_READONLY, IntPtr.Zero);
        if (rc != SQLITE_OK)
        {
            string msg = db != IntPtr.Zero ? Err(db) : ("rc=" + rc);
            if (db != IntPtr.Zero) sqlite3_close(db);
            throw new Exception("open failed: " + msg);
        }
        return db;
    }

    public static IntPtr Prepare(IntPtr db, string sql)
    {
        byte[] s = Encoding.UTF8.GetBytes(sql);
        IntPtr stmt;
        int rc = sqlite3_prepare_v2(db, s, s.Length, out stmt, IntPtr.Zero);
        if (rc != SQLITE_OK) throw new Exception("prepare failed: " + Err(db));
        return stmt;
    }

    public static int Step(IntPtr stmt) { return sqlite3_step(stmt); }
    public static int Finalize(IntPtr stmt) { return sqlite3_finalize(stmt); }
    public static int Close(IntPtr db) { return sqlite3_close(db); }
    public static int ColumnCount(IntPtr stmt) { return sqlite3_column_count(stmt); }
    public static int ColumnType(IntPtr stmt, int i) { return sqlite3_column_type(stmt, i); }
    public static long ColumnInt64(IntPtr stmt, int i) { return sqlite3_column_int64(stmt, i); }
    public static double ColumnDouble(IntPtr stmt, int i) { return sqlite3_column_double(stmt, i); }

    public static string ColumnName(IntPtr stmt, int i)
    {
        IntPtr p = sqlite3_column_name(stmt, i);
        return p == IntPtr.Zero ? null : Marshal.PtrToStringAnsi(p);
    }

    public static string ColumnText(IntPtr stmt, int i)
    {
        IntPtr p = sqlite3_column_text(stmt, i);
        if (p == IntPtr.Zero) return null;
        int n = sqlite3_column_bytes(stmt, i);
        if (n <= 0) return string.Empty;
        byte[] b = new byte[n];
        Marshal.Copy(p, b, 0, n);
        return Encoding.UTF8.GetString(b);
    }
}
'@
}

function Invoke-SqliteQuery {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Sql
    )
    $db = [WinSqlite]::Open($Path)
    $stmt = [IntPtr]::Zero
    try {
        $stmt = [WinSqlite]::Prepare($db, $Sql)
        $cols = [WinSqlite]::ColumnCount($stmt)
        $names = New-Object string[] $cols
        for ($i = 0; $i -lt $cols; $i++) { $names[$i] = [WinSqlite]::ColumnName($stmt, $i) }

        $rows = New-Object System.Collections.ArrayList
        while ($true) {
            $rc = [WinSqlite]::Step($stmt)
            if ($rc -eq 100) {
                $row = @{}
                for ($i = 0; $i -lt $cols; $i++) {
                    $t = [WinSqlite]::ColumnType($stmt, $i)
                    switch ($t) {
                        1 { $row[$names[$i]] = [WinSqlite]::ColumnInt64($stmt, $i) }
                        2 { $row[$names[$i]] = [WinSqlite]::ColumnDouble($stmt, $i) }
                        3 { $row[$names[$i]] = [WinSqlite]::ColumnText($stmt, $i) }
                        5 { $row[$names[$i]] = $null }
                        default { $row[$names[$i]] = [WinSqlite]::ColumnText($stmt, $i) }
                    }
                }
                [void]$rows.Add($row)
            }
            elseif ($rc -eq 101) { break }
            else { throw ('SQL 执行失败（step=' + $rc + '）：' + $Sql) }
        }
        return $rows
    }
    finally {
        if ($stmt -ne [IntPtr]::Zero) { [void][WinSqlite]::Finalize($stmt) }
        [void][WinSqlite]::Close($db)
    }
}
