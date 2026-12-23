# Requires just 1.23.0 or later.
import 'just/loader.just'

# List available recipes
default:
    @just --list

# Check source formatting, the pinned headers and Git whitespace
check: lint
    cd vendor/nullmoth && sha256sum --quiet --check SHA256SUMS
    git diff --check
    git diff --cached --check
