#!/usr/bin/env python3
"""测试桩：替代 scim_cli.py，用环境变量驱动 fixture，并按 userId 模式注入失败。

- group export -o <file> [...]            → 复制 $FAKE_EXPORT_FIXTURE 到 <file>
- group list                              → 输出 $FAKE_GROUP_LIST_FIXTURE
- group add-member --by-id <gid> <uid>    → 默认成功；uid 含 "fail" 模拟 SCIM 错误
- group remove-member --by-id <gid> <uid> → 同上
"""
import os
import shutil
import sys


def fail(msg, code=1):
    print(msg, file=sys.stderr)
    sys.exit(code)


def main(argv):
    if len(argv) < 2 or argv[0] != "group":
        fail(f"fake_cli: unsupported args: {argv}", 2)
    sub = argv[1]
    rest = argv[2:]

    if sub == "export":
        out = None
        i = 0
        while i < len(rest):
            if rest[i] == "-o" and i + 1 < len(rest):
                out = rest[i + 1]
                i += 2
            else:
                i += 1
        if not out:
            fail("fake_cli: group export 缺少 -o", 2)
        fixture = os.environ.get("FAKE_EXPORT_FIXTURE")
        if not fixture or not os.path.isfile(fixture):
            fail(f"fake_cli: FAKE_EXPORT_FIXTURE 未设置或不存在: {fixture}", 2)
        shutil.copy(fixture, out)
        # 注入导出失败：仍写出（部分）文件，但返回非零，模拟真实 export
        # 在个别用户反查重试用尽后 `return 1 if errors else 0` 的行为。
        if os.environ.get("FAKE_EXPORT_FAIL") == "1":
            print("✗ someuser@example.com: [503] Service Unavailable (request: fake-exp-1)",
                  file=sys.stderr)
            return 1
        return 0

    if sub == "list":
        fixture = os.environ.get("FAKE_GROUP_LIST_FIXTURE")
        if not fixture or not os.path.isfile(fixture):
            fail(f"fake_cli: FAKE_GROUP_LIST_FIXTURE 未设置或不存在: {fixture}", 2)
        with open(fixture) as f:
            sys.stdout.write(f.read())
        return 0

    if sub in ("add-member", "remove-member"):
        if "--by-id" not in rest:
            fail("fake_cli: 测试桩要求 --by-id", 2)
        positional = [a for a in rest if a != "--by-id"]
        if len(positional) < 2:
            fail(f"fake_cli: {sub} 位置参数不足: {positional}", 2)
        gid, uid = positional[0], positional[1]
        if "fail" in uid:
            print(f"✗ [429] Too Many Requests (request: fake-req-{uid})", file=sys.stderr)
            return 1
        print(f"✓ {sub} ok gid={gid} uid={uid}")
        return 0

    fail(f"fake_cli: unknown subcommand: {sub}", 2)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
