# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#   https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.

defmodule Casbin.Persist.EctoBatchTest do
  use ExUnit.Case, async: true
  alias Casbin.Enforcer
  alias Casbin.Persist.{BatchAdapter, EctoAdapter, ReadonlyFileAdapter}

  @cfile "../data/rbac.conf" |> Path.expand(__DIR__)

  # Keeps rows in the test process and gives transaction/1 and rollback/1 the
  # same all-or-nothing behaviour as a real Ecto repo.
  defmodule TxRepo do
    alias Casbin.Persist.EctoAdapter.CasbinRule

    def rows, do: Process.get(:tx_rows, [])
    def rule_lists, do: Enum.map(rows(), &CasbinRule.changeset_to_list/1)

    def insert(changeset, opts \\ [])

    def insert(%Ecto.Changeset{valid?: true} = changeset, _opts) do
      row = Ecto.Changeset.apply_changes(changeset)
      Process.put(:tx_rows, rows() ++ [row])
      {:ok, row}
    end

    def insert(changeset, _opts), do: {:error, changeset}

    def all(CasbinRule), do: rows()

    def delete_all(CasbinRule) do
      count = length(rows())
      Process.put(:tx_rows, [])
      {count, nil}
    end

    def delete_all(%Ecto.Query{wheres: wheres}) do
      calls = Process.get(:tx_delete_calls, 0) + 1
      Process.put(:tx_delete_calls, calls)

      if calls == Process.get(:tx_fail_delete_on) do
        raise "delete failed"
      end

      conditions =
        for %{params: params} <- wheres, {value, {0, field}} <- params, do: {field, value}

      {removed, kept} =
        Enum.split_with(rows(), fn row ->
          Enum.all?(conditions, fn {field, value} -> Map.get(row, field) == value end)
        end)

      Process.put(:tx_rows, kept)
      {length(removed), nil}
    end

    def transaction(fun) do
      snapshot = rows()

      try do
        {:ok, fun.()}
      rescue
        e ->
          Process.put(:tx_rows, snapshot)
          reraise e, __STACKTRACE__
      catch
        {:rollback, reason} ->
          Process.put(:tx_rows, snapshot)
          {:error, reason}
      end
    end

    def rollback(reason), do: throw({:rollback, reason})
  end

  setup do
    {:ok, e} = Enforcer.init(@cfile, EctoAdapter.new(TxRepo))
    {:ok, e: e}
  end

  describe "BatchAdapter for EctoAdapter" do
    test "inserts every rule" do
      adapter = EctoAdapter.new(TxRepo)
      rules = [{:p, ["alice", "data", "read"]}, {:p, ["bob", "data", "read"]}]

      assert BatchAdapter.add_policies(adapter, rules) == {:ok, adapter}
      assert TxRepo.rule_lists() == [["p", "alice", "data", "read"], ["p", "bob", "data", "read"]]
    end

    test "keeps none of the rules when one insert fails" do
      adapter = EctoAdapter.new(TxRepo)
      rules = [{:p, ["alice", "data", "read"]}, {:p, ["bob"]}]

      assert {:error, [v1: _]} = BatchAdapter.add_policies(adapter, rules)
      assert TxRepo.rows() == []
    end

    test "deletes every rule" do
      adapter = EctoAdapter.new(TxRepo)
      rules = [{:p, ["alice", "data", "read"]}, {:p, ["bob", "data", "read"]}]

      {:ok, adapter} =
        BatchAdapter.add_policies(adapter, rules ++ [{:p, ["carol", "data", "read"]}])

      assert BatchAdapter.remove_policies(adapter, rules) == {:ok, adapter}
      assert TxRepo.rule_lists() == [["p", "carol", "data", "read"]]
    end

    test "keeps every row when one delete fails" do
      adapter = EctoAdapter.new(TxRepo)
      rules = [{:p, ["alice", "data", "read"]}, {:p, ["bob", "data", "read"]}]
      {:ok, adapter} = BatchAdapter.add_policies(adapter, rules)
      Process.put(:tx_fail_delete_on, 2)

      assert_raise RuntimeError, fn -> BatchAdapter.remove_policies(adapter, rules) end
      assert length(TxRepo.rows()) == 2
    end

    test "returns an error when the repo is not set" do
      assert BatchAdapter.add_policies(%EctoAdapter{}, []) == {:error, "repo is not set"}
      assert BatchAdapter.remove_policies(%EctoAdapter{}, []) == {:error, "repo is not set"}
    end
  end

  describe "BatchAdapter fallback" do
    test "calls the adapter once per rule" do
      adapter = ReadonlyFileAdapter.new()

      assert BatchAdapter.add_policies(adapter, [{:p, ["alice", "data", "read"]}]) ==
               {:ok, adapter}

      assert BatchAdapter.remove_policies(adapter, [{:p, ["alice", "data", "read"]}]) ==
               {:ok, adapter}
    end
  end

  describe "enforcer batch functions with EctoAdapter" do
    test "add_policies/2 and remove_policies/2 persist the rules", %{e: e} do
      rules = [{:p, ["alice", "data", "read"]}, {:p, ["bob", "data", "read"]}]
      e = Enforcer.add_policies(e, rules)
      assert length(TxRepo.rows()) == 2

      _e = Enforcer.remove_policies(e, rules)
      assert TxRepo.rows() == []
    end

    test "add_mapping_policies/2 changes neither storage nor the enforcer on failure", %{e: e} do
      assert {:error, _} =
               Enforcer.add_mapping_policies(e, [{:g, "bob", "admin"}, {:g, "carol", ""}])

      assert TxRepo.rows() == []
      assert Enforcer.list_mapping_policies(e) == []
    end
  end

  describe "save_policies/1 with EctoAdapter" do
    test "writes rules that load back into the same enforcer", %{e: e} do
      e =
        e
        |> Enforcer.add_policies([
          {:p, ["admin", "blog_post", "write"]},
          {:p, ["bob", "blog_post", "write", "deny"]}
        ])
        |> Enforcer.add_mapping_policies([{:g, "alice", "admin"}, {:g, "bob", "admin"}])

      Process.put(:tx_rows, [])
      saved = Enforcer.save_policies(e)

      assert %EctoAdapter{} = saved.persist_adapter

      assert TxRepo.rule_lists() == [
               ["g", "alice", "admin"],
               ["g", "bob", "admin"],
               ["p", "admin", "blog_post", "write"],
               ["p", "bob", "blog_post", "write", "deny"]
             ]

      {:ok, loaded} = Enforcer.init(@cfile, EctoAdapter.new(TxRepo))
      loaded = loaded |> Enforcer.load_policies!() |> Enforcer.load_mapping_policies!()

      assert loaded.policy_set == e.policy_set
      assert loaded.mapping_policy_set == e.mapping_policy_set
      assert Enforcer.allow?(loaded, ["alice", "blog_post", "write"])

      for req <- [["bob", "blog_post", "write"], ["carol", "blog_post", "write"]] do
        assert Enforcer.allow?(loaded, req) == Enforcer.allow?(e, req)
      end
    end

    test "keeps the enforcer usable afterwards", %{e: e} do
      e =
        e
        |> Enforcer.add_policy({:p, ["admin", "blog_post", "write"]})
        |> Enforcer.save_policies()

      e = Enforcer.add_policy(e, {:p, ["admin", "blog_post", "read"]})

      assert length(Enforcer.list_policies(e)) == 2
      assert length(TxRepo.rows()) == 2
    end

    test "keeps the stored rules when an insert fails", %{e: e} do
      e = Enforcer.add_policy(e, {:p, ["admin", "blog_post", "write"]})
      e = %{e | persist_adapter: ReadonlyFileAdapter.new()}
      e = Enforcer.add_mapping_policy(e, {:g, "carol", ""})
      e = %{e | persist_adapter: EctoAdapter.new(TxRepo)}

      assert {:error, [v1: _]} = Enforcer.save_policies(e)
      assert TxRepo.rule_lists() == [["p", "admin", "blog_post", "write"]]
      assert_raise RuntimeError, fn -> Enforcer.save_policies!(e) end
    end
  end
end
