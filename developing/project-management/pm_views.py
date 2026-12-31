#!/usr/bin/env python3
"""Manage a table's views, the way the web client does.

HomunCast has no view routes. A view is a row of the workspace's `_config`
table (tables, `_config` included, are created by the web frontend, not here):

    type 'view'         data {table_id, name, type, config}   row_id is the view_id
    type 'view_orders'  data {table_id, order, default_view, view_config}

Reads HC_API and HC_AUTH_HEADER like hc_api.sh, which wraps every command here.
"""

from __future__ import annotations

import json
import os
import sys
import urllib.parse
import urllib.request


def call(method: str, path: str, body: object = None) -> object:
    name, value = os.environ["HC_AUTH_HEADER"].split(":", 1)
    request = urllib.request.Request(
        os.environ["HC_API"] + path,
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={name: value.strip(), "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        text = response.read()
    return json.loads(text) if text else None


class Config:
    """The `_config` table of the workspace that holds `table_id`."""

    def __init__(self, table_id: int) -> None:
        self.table_id = table_id
        workspace = call("GET", f"/tables/{table_id}")["workspace_id"]
        found = [t for t in call("GET", "/tables")
                 if t["workspace_id"] == workspace and t["table_name"] == "_config"]
        if not found:
            sys.exit("no `_config` table: open the table once in the web frontend, which creates it")
        table = found[0]
        self.rows = f"/tables/{table['table_id']}/rows"
        self.id = table["table_id"]
        self.col = {c["name"]: c["column_id"] for c in table["columns"]}

    def entries(self) -> list[tuple[int, str, dict]]:
        query = urllib.parse.urlencode({"table_ids": json.dumps([self.id]), "desc": "false"})
        found = []
        for row in call("GET", f"/rows?{query}")["items"]:
            data = json.loads(row["row_data"][self.col["data"]])
            if data["table_id"] == self.table_id:
                found.append((row["row_id"], row["row_data"][self.col["type"]], data))
        return found

    def write(self, row_id: int | None, kind: str, data: dict) -> int:
        row = {"row_data": {self.col["type"]: kind,
                            self.col["data"]: json.dumps({**data, "table_id": self.table_id})}}
        if row_id is None:
            return call("POST", self.rows, row)["row_id"]
        return call("PATCH", f"{self.rows}/{row_id}", row)["row_id"]

    def views(self) -> list[dict]:
        return [{"view_id": row_id, **{k: v for k, v in data.items() if k != "table_id"}}
                for row_id, kind, data in self.entries() if kind == "view"]


def main(command: str, *args: str) -> object:
    config = Config(int(args[0]))
    if command == "view-list":
        return config.views()
    if command == "view-create":
        view = {"config": {}, **json.loads(args[1])}
        return {"view_id": config.write(None, "view", view), **view}
    view_id = int(args[1])
    view = next((v for v in config.views() if v["view_id"] == view_id), None)
    if view is None:
        sys.exit(f"view {view_id} not found")
    if command == "view-get":
        return view
    if command == "view-update":
        view = {**view, **json.loads(args[2])}
        del view["view_id"]
        config.write(view_id, "view", view)
        return {"view_id": view_id, **view}
    if command == "view-delete":
        return call("DELETE", f"{config.rows}/{view_id}")
    sys.exit(f"unknown command {command!r}")


if __name__ == "__main__":
    print(json.dumps(main(*sys.argv[1:])))
