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

defmodule Casbin.Persist.ReadonlyFileAdapterTest do
  use ExUnit.Case, async: true
  alias Casbin.Persist.PersistAdapter
  alias Casbin.Persist.ReadonlyFileAdapter
  doctest Casbin.Persist.ReadonlyFileAdapter

  describe "given a policy file" do
    @pfile "../data/acl.csv" |> Path.expand(__DIR__)

    test "loads all of the policies" do
      expected =
        {:ok,
         [
           ["p", "alice", "blog_post", "create"],
           ["p", "alice", "blog_post", "delete"],
           ["p", "alice", "blog_post", "modify"],
           ["p", "alice", "blog_post", "read"],
           ["p", "bob", "blog_post", "read"],
           ["p", "peter", "blog_post", "create"],
           ["p", "peter", "blog_post", "modify"],
           ["p", "peter", "blog_post", "read"]
         ]}

      loaded =
        ReadonlyFileAdapter.new(@pfile)
        |> PersistAdapter.load_policies()

      assert loaded === expected
    end
  end

  describe "given a policy file written by other tools" do
    @cfile "../data/rbac.conf" |> Path.expand(__DIR__)

    setup do
      pfile =
        Path.join(System.tmp_dir!(), "casbin_ex_policy_#{System.unique_integer([:positive])}.csv")

      File.write!(
        pfile,
        "\uFEFFp, reader, blog_post, read\r\n" <>
          "   \r\n" <>
          "  # a comment\r\n" <>
          "p, reader, blog_post, read\r\n" <>
          ~S|p, "x, y", "say ""hi""", keyMatch(r.obj, p.obj)| <>
          "\r\n" <>
          "g, bob, reader\r\n" <>
          "g, bob, reader\r\n"
      )

      on_exit(fn -> File.rm(pfile) end)
      {:ok, pfile: pfile}
    end

    test "skips the byte order mark, CRLF, blank lines, comments and duplicates", %{pfile: pfile} do
      assert ReadonlyFileAdapter.new(pfile) |> PersistAdapter.load_policies() ===
               {:ok,
                [
                  ["p", "reader", "blog_post", "read"],
                  ["p", "x, y", "say \"hi\"", "keyMatch(r.obj, p.obj)"],
                  ["g", "bob", "reader"]
                ]}
    end

    test "loads into the enforcer", %{pfile: pfile} do
      {:ok, e} = Casbin.Enforcer.init(@cfile)

      e =
        e
        |> Casbin.Enforcer.load_policies!(pfile)
        |> Casbin.Enforcer.load_mapping_policies!(pfile)

      assert Casbin.Enforcer.allow?(e, ["bob", "blog_post", "read"])
      refute Casbin.Enforcer.allow?(e, ["bob", "blog_post", "create"])
    end
  end
end
