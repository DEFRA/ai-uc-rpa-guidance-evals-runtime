#!/bin/bash

# Fails if any dependency or image reference is not pinned per the AICE
# Python and Docker style guides:
#   - pyproject.toml dependencies must use exact (==) versions
#   - Dockerfile FROM lines must have an exact tag, not `latest`, and no ARG
#   - Compose image: lines must be pinned as image:tag@sha256:<digest>
set -euo pipefail

errors=0

check_pyproject_toml() {
  local filename="$1"
  local in_list=false
  local unpinned=()

  if [[ ! -f "$filename" ]]; then
    echo "ERROR: File not found: $filename"
    return 1
  fi

  while IFS= read -r line; do
    if [[ "$line" =~ ^(dependencies|dev)[[:space:]]*=[[:space:]]*\[ ]]; then
      in_list=true
      continue
    fi

    if [[ "$in_list" == true ]]; then
      if [[ "$line" =~ ^[[:space:]]*\] ]]; then
        in_list=false
        continue
      fi

      if [[ "$line" =~ \"([^\"]+)\" ]]; then
        local dep="${BASH_REMATCH[1]}"
        [[ "$dep" == *==* ]] || unpinned+=("$dep")
      fi
    fi
  done < "$filename"

  if [[ ${#unpinned[@]} -gt 0 ]]; then
    echo "ERROR: Unpinned dependencies found in $filename:"
    printf '  %s\n' "${unpinned[@]}"
    return 1
  fi
}

check_dockerfile() {
  local filename="$1"
  local stages=()
  local failed=0

  while IFS= read -r line; do
    [[ "$line" =~ ^[[:space:]]*FROM[[:space:]] ]] || continue

    # Drop the FROM keyword and any --platform style flags
    local args image
    read -ra args <<< "$line"
    image=""
    for arg in "${args[@]:1}"; do
      [[ "$arg" == --* ]] && continue
      image="$arg"
      break
    done

    if [[ "$line" =~ [[:space:]][Aa][Ss][[:space:]]+([^[:space:]]+) ]]; then
      stages+=("${BASH_REMATCH[1]}")
    fi

    if [[ "$image" == *'${'* || "$image" == *'$'* ]]; then
      echo "ERROR: $filename: image built from an ARG: $line"
      failed=1
      continue
    fi

    [[ "$image" == "scratch" ]] && continue
    local stage is_stage=false
    for stage in "${stages[@]}"; do
      [[ "$image" == "$stage" ]] && is_stage=true
    done
    [[ "$is_stage" == true ]] && continue

    local name="${image%%@*}"
    local tag=""
    [[ "${name##*/}" == *:* ]] && tag="${name##*:}"
    if [[ -z "$tag" || "$tag" == "latest" ]]; then
      echo "ERROR: $filename: base image has no exact tag: $line"
      failed=1
    fi
  done < "$filename"

  return $failed
}

check_compose() {
  local filename="$1"
  local failed=0

  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*image:[[:space:]]*[\"\']?([^\"\'[:space:]]+) ]]; then
      local image="${BASH_REMATCH[1]}"
      local name="${image%%@*}"
      if [[ "$image" != *@sha256:* || "${name##*/}" != *:* ]]; then
        echo "ERROR: $filename: image not pinned as image:tag@sha256:<digest>: $image"
        failed=1
      fi
    fi
  done < "$filename"

  return $failed
}

check_pyproject_toml "pyproject.toml" || errors=1

while IFS= read -r -d '' file; do
  check_dockerfile "$file" || errors=1
done < <(find . -path ./node_modules -prune -o -path ./.venv -prune -o -name 'Dockerfile*' -type f -print0)

while IFS= read -r -d '' file; do
  check_compose "$file" || errors=1
done < <(find . -maxdepth 1 \( -name 'compose*.yml' -o -name 'compose*.yaml' -o -name 'docker-compose*.yml' -o -name 'docker-compose*.yaml' \) -type f -print0)

if [[ $errors -ne 0 ]]; then
  exit 1
fi

echo "All dependencies are properly pinned."
