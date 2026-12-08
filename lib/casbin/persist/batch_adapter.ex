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

defprotocol Casbin.Persist.BatchAdapter do
  @moduledoc """
  Persists several policy rules in one call.

  Adapters that can write a batch atomically, such as
  `Casbin.Persist.EctoAdapter`, implement this protocol. Any other
  `Casbin.Persist.PersistAdapter` falls back to adding or removing the
  rules one by one, stopping at the first error.
  """
  @fallback_to_any true

  @doc """
  Adds the policy rules in `policies`, each a `{key, attr_values}` tuple.
  """
  def add_policies(adapter, policies)

  @doc """
  Removes the policy rules in `policies`, each a `{key, attr_values}` tuple.
  """
  def remove_policies(adapter, policies)
end

defimpl Casbin.Persist.BatchAdapter, for: Any do
  alias Casbin.Persist.PersistAdapter

  def add_policies(adapter, policies),
    do: each(adapter, policies, &PersistAdapter.add_policy/2)

  def remove_policies(adapter, policies),
    do: each(adapter, policies, &PersistAdapter.remove_policy/2)

  defp each(adapter, policies, fun) do
    Enum.reduce_while(policies, {:ok, adapter}, fn policy, {:ok, adapter} ->
      case fun.(adapter, policy) do
        {:ok, adapter} -> {:cont, {:ok, adapter}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end
end
