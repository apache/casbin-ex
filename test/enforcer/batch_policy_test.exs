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

defmodule Casbin.Enforcer.BatchPolicyTest do
  use ExUnit.Case, async: true
  alias Casbin.Enforcer

  @cfile "../data/rbac.conf" |> Path.expand(__DIR__)
  @domain_cfile "../data/rbac_domain.conf" |> Path.expand(__DIR__)

  setup do
    {:ok, e} = Enforcer.init(@cfile)
    :rand.seed(:exsss, {1, 2, 3})

    rules =
      for _ <- 1..300, uniq: true do
        {:p, ["u#{:rand.uniform(50)}", "o#{:rand.uniform(20)}", "read"]}
      end

    mappings =
      for _ <- 1..300, uniq: true do
        {:g, "u#{:rand.uniform(50)}", "r#{:rand.uniform(20)}"}
      end

    {:ok, e: e, rules: rules, mappings: mappings}
  end

  defp sample(list), do: Enum.map(1..:rand.uniform(60), fn _ -> Enum.random(list) end)

  describe "add_policies/2" do
    test "matches adding the rules one by one", %{e: e, rules: rules} do
      bulk = Enforcer.add_policies(e, rules)
      loop = Enum.reduce(rules, e, &Enforcer.add_policy(&2, &1))

      assert bulk.policies == loop.policies
      assert bulk.policy_set == loop.policy_set
    end

    test "adds nothing when a rule already exists", %{e: e} do
      e = Enforcer.add_policy(e, {:p, ["alice", "data", "read"]})

      assert Enforcer.add_policies(e, [
               {:p, ["bob", "data", "read"]},
               {:p, ["alice", "data", "read"]}
             ]) == {:error, :already_existed}
    end

    test "adds a rule listed twice once", %{e: e} do
      rule = {:p, ["alice", "data", "read"]}
      e = Enforcer.add_policies(e, [rule, rule])

      assert length(Enforcer.list_policies(e)) == 1
    end

    test "rejects an undefined key", %{e: e} do
      assert {:error, _} = Enforcer.add_policies(e, [{:p9, ["alice", "data", "read"]}])
    end

    test "raises in the bang version", %{e: e} do
      e = Enforcer.add_policy(e, {:p, ["alice", "data", "read"]})

      assert_raise ArgumentError, fn ->
        Enforcer.add_policies!(e, [{:p, ["alice", "data", "read"]}])
      end
    end
  end

  describe "remove_policies/2" do
    test "matches removing the rules one by one", %{e: e, rules: rules} do
      e = Enforcer.add_policies(e, rules)

      for _ <- 1..20 do
        victims = sample(rules) ++ [{:p, ["missing", "rule", "read"]}]
        bulk = Enforcer.remove_policies(e, victims)

        loop =
          Enum.reduce(victims, e, fn rule, acc ->
            case Enforcer.remove_policy(acc, rule) do
              {:error, :nonexistent} -> acc
              acc -> acc
            end
          end)

        assert bulk.policies == loop.policies
        assert bulk.policy_set == loop.policy_set
      end
    end

    test "returns an error when no rule exists", %{e: e} do
      assert Enforcer.remove_policies(e, [{:p, ["alice", "data", "read"]}]) ==
               {:error, :nonexistent}
    end

    test "updates allow?/2", %{e: e} do
      e =
        Enforcer.add_policies(e, [
          {:p, ["alice", "data", "read"]},
          {:p, ["alice", "data", "write"]}
        ])

      e = Enforcer.remove_policies(e, [{:p, ["alice", "data", "write"]}])

      assert Enforcer.allow?(e, ["alice", "data", "read"])
      refute Enforcer.allow?(e, ["alice", "data", "write"])
    end
  end

  describe "add_mapping_policies/2" do
    test "matches adding the mappings one by one", %{e: e, mappings: mappings} do
      bulk = Enforcer.add_mapping_policies(e, mappings)
      loop = Enum.reduce(mappings, e, &Enforcer.add_mapping_policy(&2, &1))

      assert bulk.mapping_policies == loop.mapping_policies
      assert bulk.mapping_policy_set == loop.mapping_policy_set
      assert_same_roles(bulk, loop, mappings)
    end

    test "adds nothing when a mapping already exists", %{e: e} do
      e = Enforcer.add_mapping_policy(e, {:g, "bob", "admin"})

      assert Enforcer.add_mapping_policies(e, [{:g, "alice", "admin"}, {:g, "bob", "admin"}]) ==
               {:error, :already_existed}
    end

    test "rejects an unknown mapping name", %{e: e} do
      assert Enforcer.add_mapping_policies(e, [{:g2, "bob", "admin"}]) ==
               {:error, "mapping name not found: `g2`"}
    end

    test "supports domains" do
      {:ok, e} = Enforcer.init(@domain_cfile)
      e = Enforcer.add_mapping_policies(e, [{:g, "bob", "admin", "d1"}])
      %Enforcer{env: %{g: g}} = e

      assert g.("bob", "admin", "d1")
      refute g.("bob", "admin", "d2")
    end
  end

  describe "remove_mapping_policies/2" do
    test "matches removing the mappings one by one", %{e: e, mappings: mappings} do
      e = Enforcer.add_mapping_policies(e, mappings)

      for _ <- 1..20 do
        victims = sample(mappings) ++ [{:g, "missing", "role"}]
        bulk = Enforcer.remove_mapping_policies(e, victims)
        loop = Enum.reduce(victims, e, &Enforcer.remove_mapping_policy(&2, &1))

        assert bulk.mapping_policies == loop.mapping_policies
        assert bulk.mapping_policy_set == loop.mapping_policy_set
        assert_same_roles(bulk, loop, mappings)
      end
    end

    test "rejects an unknown mapping name", %{e: e} do
      assert Enforcer.remove_mapping_policies(e, [{:g2, "bob", "admin"}]) ==
               {:error, "mapping name not found: `g2`"}
    end
  end

  defp assert_same_roles(%Enforcer{env: %{g: g1}}, %Enforcer{env: %{g: g2}}, mappings) do
    for {:g, user, _} <- mappings, {:g, _, role} <- mappings do
      assert g1.(user, role) == g2.(user, role)
    end
  end
end
