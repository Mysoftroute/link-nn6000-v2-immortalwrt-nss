#!/usr/bin/env python3
"""向 LuCI 状态概览页 10_system.js 注入 NSS 使用情况显示。

数据源为自定义 rpcd 对象 nss_status.get（Files/usr/libexec/rpcd/nss_status），
与具体 LuCI 版本无关：新增加载项置于 Promise.all 末尾，渲染时取 data 最后一项。
"""
import sys
from pathlib import Path

if len(sys.argv) != 2:
    raise SystemExit("用法: patch_luci_nss.py <10_system.js>")

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")

if "callNssStatus" in text:
    print("  NSS 概览补丁已存在，跳过")
    sys.exit(0)

replacements = [
    (
        "return baseclass.extend({",
        "var callNssStatus = rpc.declare({ object: 'nss_status', method: 'get', expect: {} });\n"
        "return baseclass.extend({",
    ),
    (
        "return Promise.all([",
        "return Promise.all([\n\t\t\tL.resolveDefault(callNssStatus(), {}),",
    ),
    (
        "render: function(data) {",
        "render: function(data) {\n\t\tvar nssinfo = data[data.length - 1] || {};",
    ),
    (
        "var fields = [",
        "var fields = [\n\t\t\t_('NSS 使用情况'), nssinfo.summary || '-',",
    ),
]

for anchor, insertion in replacements:
    if text.count(anchor) != 1:
        raise SystemExit(f"锚点不唯一或不存在，无法注入 NSS 概览: {anchor!r} (count={text.count(anchor)})")
    text = text.replace(anchor, insertion, 1)

path.write_text(text, encoding="utf-8")
print("  已注入 callNssStatus / NSS 使用情况字段")
