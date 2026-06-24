#!/usr/bin/env python3
"""Example E2E 测试 setup：建测试组 + 200 测试用户 + 生成计划/配置文件。

所有资源用 aco-test- 前缀，便于隔离与清理。可重复运行（已存在则复用）。
产物写到 cost-opt/tests/example/。
"""
import csv
import json
import os
import random
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", ".."))
from aws_idc_scim import SCIMClient, SCIMUser, SCIMName, SCIMEmail, SCIMGroup  # noqa: E402

N_USERS = 200
N_UPGRADE = 110
SEED = 42
PREFIX = "aco-test-"
BASELINE_GROUP = "aco-test-pro"
HIGH_GROUPS = {
    "proplus": "aco-test-proplus",
    "promax": "aco-test-promax",
    "power": "aco-test-power",
}
EXAMPLE_DIR = os.path.join(os.path.dirname(__file__), "example")


def load_config():
    root = os.path.join(os.path.dirname(__file__), "..", "..")
    with open(os.path.join(root, "scim-config.json")) as f:
        return json.load(f)


def ensure_group(client, name):
    g = client.find_group_by_name(name)
    if g and g.id:
        return g.id
    created = client.create_group(SCIMGroup(displayName=name))
    return created.id


def ensure_user(client, idx):
    uname = f"{PREFIX}{idx:04d}@example.com"
    existing = client.find_user_by_username(uname)
    if existing and existing.id:
        return existing.id, uname
    u = SCIMUser(
        userName=uname,
        displayName=f"ACO Test {idx:04d}",
        name=SCIMName(givenName="ACO", familyName=f"Test{idx:04d}"),
        emails=[SCIMEmail(value=uname, type="work", primary=True)],
        active=True,
    )
    created = client.create_user(u)
    return created.id, uname


def main():
    os.makedirs(EXAMPLE_DIR, exist_ok=True)
    cfg = load_config()
    client = SCIMClient(cfg["scim_endpoint"], cfg["scim_token"])
    try:
        print("== 建测试组 ==")
        gids = {"pro": ensure_group(client, BASELINE_GROUP)}
        for lvl, gname in HIGH_GROUPS.items():
            gids[lvl] = ensure_group(client, gname)
            print(f"  {gname} [{gids[lvl]}]")
        print(f"  {BASELINE_GROUP} [{gids['pro']}]")

        print(f"== 建 {N_USERS} 测试用户 ==")
        user_ids = []
        for i in range(1, N_USERS + 1):
            uid, uname = ensure_user(client, i)
            user_ids.append(uid)
            if i % 25 == 0:
                print(f"  已处理 {i}/{N_USERS}")

        with open(os.path.join(EXAMPLE_DIR, "user_ids.txt"), "w") as f:
            f.write("\n".join(user_ids) + "\n")

        # tiers 配置（高级三档，baseline=pro）—— 用于 upgrade / clear
        with open(os.path.join(EXAMPLE_DIR, "example_tiers.json"), "w") as f:
            json.dump({"baseline_group": BASELINE_GROUP, "tiers": HIGH_GROUPS}, f, indent=2)
        # baseline 专用 tiers（把 pro 放进 tiers 以便用 append 加保底）
        with open(os.path.join(EXAMPLE_DIR, "example_tiers_baseline.json"), "w") as f:
            json.dump({"baseline_group": BASELINE_GROUP, "tiers": {"pro": BASELINE_GROUP}}, f, indent=2)
        # reset 专用 tiers（把全部 4 个组都放进 tiers，让 clear 一次清空 4 组，
        # 仅用于测试前置归零，使全量测试从干净状态开始）
        reset_tiers = {"pro": BASELINE_GROUP}
        reset_tiers.update(HIGH_GROUPS)
        with open(os.path.join(EXAMPLE_DIR, "example_tiers_reset.json"), "w") as f:
            json.dump({"baseline_group": BASELINE_GROUP, "tiers": reset_tiers}, f, indent=2)

        # baseline 计划：200 人 @ pro
        with open(os.path.join(EXAMPLE_DIR, "baseline_plan.csv"), "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["userId", "level"])
            for uid in user_ids:
                w.writerow([uid, "pro"])

        # upgrade 计划：随机 110 人，随机高级档
        random.seed(SEED)
        chosen = random.sample(user_ids, N_UPGRADE)
        levels = list(HIGH_GROUPS.keys())
        with open(os.path.join(EXAMPLE_DIR, "upgrade_plan.csv"), "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["userId", "level"])
            for uid in chosen:
                w.writerow([uid, random.choice(levels)])

        with open(os.path.join(EXAMPLE_DIR, "chosen_110.txt"), "w") as f:
            f.write("\n".join(chosen) + "\n")

        print(f"== setup 完成：{len(user_ids)} 用户，升级 {len(chosen)} 人 ==")
        print(f"产物目录: {EXAMPLE_DIR}")
    finally:
        client.close()


if __name__ == "__main__":
    main()
