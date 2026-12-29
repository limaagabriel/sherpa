#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-projects/backend.sh   (backend_load does it)
# The GitHub project board (backend.type github-projects): a GitHub board where a card's column sets
# the stage. It loads ../github-issues/backend.sh, which defines the five functions and tells the two
# kinds of board apart by BACKEND_GITHUB_PROJECT_URL. Read that header for the rules.
# Input:  as ../github-issues/backend.sh, plus BACKEND_GITHUB_PROJECT_URL (not empty).
# Output: the five functions. No card's Status is ever written.
# Exit:   0.
source "$(dirname "${BASH_SOURCE[0]}")/../github-issues/backend.sh"
