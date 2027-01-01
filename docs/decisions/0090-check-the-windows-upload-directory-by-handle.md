# 0090. Check the Windows upload directory by handle

Date: 2027-01-01. Pull request: #2529. Issue: #2519.

## What was chosen

On Windows, create the upload directory with the effective user's security
identifier as owner and a protected access list granting only that user full
control of the directory and its children. At each selection, read the file
attributes, owner and access list through one handle opened with
`FILE_FLAG_OPEN_REPARSE_POINT`. Accept a real directory owned by that user
with one protected allow entry for that user that permits file creation and
applies to the directory and its files.

## Why

Crystal reports the same Unix mode for writable Windows directories with
different access lists. Windows can apply the owner and access list at
creation, including when the user's temporary directory allows other accounts.
Another worker can win the name. Both workers check what they open. A saved
fallback name goes through the same check on the next request.

## Evidence

[Amber CI run 2520](https://github.com/amberframework/amber/actions/runs/53197837707/job/164738104730)
ran the generated Pet example on the unchanged framework. The form failed to
redirect. Both the upload and the fields-only body copy raised `IO::Error`.
The directory specs exercise the selector with a real change to the access
list and vary the owner and grants independently using Windows descriptors.

## Rejected

- Applying Unix mode bits on Windows rejects every ordinary upload directory.
- Relying on the parent directory's permissions makes this behavior depend on
  the account that set up the parent.
- Rewriting the permissions on an existing directory could change a directory
  set up by someone else. Amber chooses a private fallback instead.

## What would change it

A Windows directory with a different access list shape could be accepted
once a test shows that it permits the same file operations and confines
both directory and file access to the effective user.
