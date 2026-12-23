#!/usr/bin/env bash
set -euo pipefail

flags=(--dry-run --Werror)
if [[ $1 == correct ]]; then
    flags=(-i)
fi

# Check the style file even before the first native source lands.
clang-format --style=file --dump-config >/dev/null
git ls-files --cached --others --exclude-standard -z |
    while IFS= read -r -d '' path; do
        case "/$path" in
            */vendor/* | */third_party/* | */generated/*) continue ;;
            *.c | *.cc | *.cpp | *.cxx | *.h | *.hh | *.hpp | *.hxx | *.m | *.mm)
                [[ -f $path && ! -L $path ]] || continue
                clang-format "${flags[@]}" -- "./$path"
                ;;
        esac
    done
