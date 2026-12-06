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

defmodule Casbin.Persist.ReadonlyFileAdapter do
  @moduledoc """
  A read-only file adapter for loading policies from files.
  """
  alias Casbin.Persist.PersistAdapter

  defstruct policy_file: nil

  def new do
    %__MODULE__{policy_file: nil}
  end

  def new(pfile) do
    %__MODULE__{policy_file: pfile}
  end

  @doc false
  # Reads the policy rules of a CSV policy file. A UTF-8 byte order mark, CRLF line
  # endings, blank lines, comments and duplicate rules are skipped, and a field wrapped
  # in double quotes may contain commas, with "" standing for one double quote.
  def read_policy_file(pfile) do
    pfile
    |> File.read!()
    |> String.replace_prefix("\uFEFF", "")
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
    |> Enum.map(&parse_policy_line(&1, []))
    |> Enum.uniq()
  end

  defp parse_policy_line(line, fields) do
    case take_field(String.trim_leading(line)) do
      {field, nil} -> Enum.reverse([field | fields])
      {field, rest} -> parse_policy_line(rest, [field | fields])
    end
  end

  defp take_field("\"" <> quoted = field) do
    with {:ok, value, rest} <- unquote_field(quoted, ""),
         {:ok, rest} <- after_quoted_field(String.trim_leading(rest)) do
      {value, rest}
    else
      _ -> take_plain_field(field, 0, 0)
    end
  end

  defp take_field(field), do: take_plain_field(field, 0, 0)

  defp unquote_field(<<"\"\"", rest::binary>>, acc), do: unquote_field(rest, acc <> "\"")
  defp unquote_field(<<"\"", rest::binary>>, acc), do: {:ok, acc, rest}

  defp unquote_field(<<c::utf8, rest::binary>>, acc),
    do: unquote_field(rest, <<acc::binary, c::utf8>>)

  defp unquote_field(_, _acc), do: :error

  defp after_quoted_field(""), do: {:ok, nil}
  defp after_quoted_field("," <> rest), do: {:ok, rest}
  defp after_quoted_field(_), do: :error

  # Commas inside parentheses or brackets, as in keyMatch(r.obj, p.obj), do not end a field.
  defp take_plain_field(line, i, _depth) when i == byte_size(line), do: {String.trim(line), nil}

  defp take_plain_field(line, i, depth) do
    case :binary.at(line, i) do
      ?, when depth == 0 ->
        {String.trim(binary_part(line, 0, i)), binary_part(line, i + 1, byte_size(line) - i - 1)}

      c when c in [?(, ?[] ->
        take_plain_field(line, i + 1, depth + 1)

      c when c in [?), ?]] ->
        take_plain_field(line, i + 1, max(depth - 1, 0))

      _ ->
        take_plain_field(line, i + 1, depth)
    end
  end

  defimpl PersistAdapter, for: Casbin.Persist.ReadonlyFileAdapter do
    alias Casbin.Persist.ReadonlyFileAdapter

    # Position of each `vN` filter key within a rule's value list.
    @value_indexes %{v0: 0, v1: 1, v2: 2, v3: 3, v4: 4, v5: 5, v6: 6}

    def load_policies(%Casbin.Persist.ReadonlyFileAdapter{policy_file: nil}) do
      {:ok, []}
    end

    def load_policies(adapter) do
      {:ok, ReadonlyFileAdapter.read_policy_file(adapter.policy_file)}
    end

    def load_policies(_adapter, pfile) do
      {:ok, ReadonlyFileAdapter.read_policy_file(pfile)}
    end

    @doc """
    Loads filtered policies from a file.

    The filter is applied in-memory after loading all policies.
    Note: For file-based adapters, filtering does not improve performance
    as all data must be read from disk anyway.

    ## Examples

        filter = %{ptype: "p", v3: "org:tenant_123"}
        PersistAdapter.load_filtered_policy(adapter, filter)
    """
    def load_filtered_policy(%Casbin.Persist.ReadonlyFileAdapter{policy_file: nil}, _filter) do
      {:ok, []}
    end

    def load_filtered_policy(adapter, filter) when is_map(filter) do
      case load_policies(adapter) do
        {:ok, policies} ->
          filtered_policies = apply_filter(policies, filter)
          {:ok, filtered_policies}

        error ->
          error
      end
    end

    defp apply_filter(policies, filter) do
      Enum.filter(policies, fn policy ->
        matches_filter?(policy, filter)
      end)
    end

    defp matches_filter?(policy, filter) do
      Enum.all?(filter, fn {key, value} ->
        policy_value = get_policy_value(policy, key)
        matches_value?(policy_value, value)
      end)
    end

    defp get_policy_value([ptype | _values], :ptype), do: ptype

    defp get_policy_value([_ptype | values], key) do
      case Map.fetch(@value_indexes, key) do
        {:ok, index} -> Enum.at(values, index)
        :error -> nil
      end
    end

    defp matches_value?(policy_value, filter_value) when is_list(filter_value) do
      policy_value in filter_value
    end

    defp matches_value?(policy_value, filter_value) do
      policy_value == filter_value
    end

    def add_policy(adapter, _policy) do
      {:ok, adapter}
    end

    def save_policies(adapter, _policies) do
      {:ok, adapter}
    end

    def remove_policy(adapter, _policy) do
      {:ok, adapter}
    end

    def remove_filtered_policy(adapter, _key, _idx, _attrs) do
      {:ok, adapter}
    end
  end
end
