#!/usr/bin/env bash
# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements. See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership. The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License. You may obtain a copy of the License at
#
#   https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied. See the License for the
# specific language governing permissions and limitations
# under the License.

set -euo pipefail

tag=$1
digest=$2
mode=${3:---dry-run}
if [[ ! "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ||
      ! "$digest" =~ ^[a-f0-9]{128}$ || $# -gt 3 ||
      ( "$mode" != --dry-run && "$mode" != --publish ) ]]; then
  echo "Usage: bash scripts/publish_hex.sh vX.Y.Z SHA512 [--dry-run|--publish]" >&2
  exit 1
fi

version=${tag#v}
commit=$(git rev-parse --verify "refs/tags/$tag^{commit}")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
name="apache-casbin-ex-$version-incubating-src"
archive="$name.tar.gz"
base=https://downloads.apache.org/incubator/casbin
url="$base/casbin-ex-$version-incubating"
git archive --format=tar --prefix="$name/" "$commit" > "$work/tag.tar"

cd "$work"
for file in "$archive" "$archive.sha512" "$archive.asc"; do
  curl -fsSL --proto '=https' "$url/$file" -o "$file"
done
curl -fsSL --proto '=https' "$base/KEYS" -o KEYS
printf '%s  %s\n' "$digest" "$archive" > expected.sha512
cmp expected.sha512 "$archive.sha512"
sha512sum --strict --check expected.sha512
export GNUPGHOME="$work/keys"
mkdir -m 700 "$GNUPGHOME"
gpg --batch --import KEYS
gpg --batch --no-auto-key-retrieve --verify "$archive.asc" "$archive"
gzip -dc "$archive" | cmp tag.tar -

# Build only from the signed distribution. No checkout files or cached deps.
tar -xzf "$archive"
cd "$name"
export MIX_ENV=prod
sha512sum mix.lock > "$work/lock.sha512"
mix deps.get --only prod
sha512sum --check "$work/lock.sha512"
mix hex.build
sha256sum "casbin-$version.tar"
mix hex.publish package --dry-run --yes

sha512sum --check "$work/lock.sha512"
status=$(curl -sS -o /dev/null -w '%{http_code}' "https://hex.pm/api/packages/casbin/releases/$version")
if [[ "$status" != 404 ]]; then
  echo "Expected an absent Hex release, received HTTP $status. Check Hex before proceeding." >&2
  exit 1
fi
if [[ "$mode" == --publish ]]; then
  mix hex.publish package --yes
fi
