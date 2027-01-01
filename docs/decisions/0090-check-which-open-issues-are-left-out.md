# 0090. Check which open issues are left out of the release table

Date: 2027-01-01. Pull request: #2528. Issue: #2521.

## What was chosen

Keep the visible count. For a nonempty set, append one HTML comment with
the SHA-256 checksum of the distinct omitted `OWNER/REPO#N` strings, sorted
and joined with a newline between entries. The check recomputes that set
from open issues without a written or generated row.

## Why

When one omitted issue closes and another opens, a count alone stays the
same. The release workflow can check the set without the maintainer's
exclusion file. The order GitHub returns and changes to issue titles have
no bearing on which issues were left out. Zero already identifies one set.

## Evidence

The [table tests](../../scripts/open_issue_table_test.rb) exchange issues
between repositories, reorder them and regenerate the page.
The [release check](../../scripts/check_known_issues_test.rb) returns
failure for an exchange that passed on the previous checker.

## Rejected

Listing omitted IDs in the page would publish the entries the
[release checklist](../RELEASE_CHECKLIST.md) keeps outside the repository.

## What would change it

Revisit the checksum if the release workflow gains access to the original
exclusion file and can compare the sets directly.
