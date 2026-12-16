# 0066. The encryption key file is looked up under AMBER_ROOT

Date: 2026-12-16. Pull request: to be opened after #2228. Issue: #2229.

## What was chosen
`Amber::Support::FileEncryptor.encryption_key` called without a file returns the first key it finds, in this order:

1. `AMBER_ENCRYPTION_KEY`, when it is set and not blank.
2. `<AMBER_ROOT>/.encryption_key`, when `AMBER_ROOT` is set and the file exists. A relative `AMBER_ROOT` is expanded against the working directory.
3. `./.encryption_key` in the working directory, as before.

The candidate files come from `FileEncryptor.list_of_key_file_paths(amber_root : String?) : Array(String)`; a path naming the same file as an earlier one is left out, so `AMBER_ROOT` set to the working directory names one file. The first file that exists is the one used. When its first line is blank, `Amber::Exceptions::EncryptionKeyMissing` names that file; when its key is shorter than 32 bytes, `Amber::Exceptions::ConfigurationError` names that file. Neither falls through to the next file. When no file exists, `EncryptionKeyMissing` names every file tried and the variable: `Encryption key not found. Please set it via '<root>/.encryption_key' or './.encryption_key' or 'ENV[AMBER_ENCRYPTION_KEY]'.` A file passed as an argument is the only one read, as before.

Behavior changes in this beta: with `AMBER_ROOT` set and both key files present, the root's key is used instead of the working directory's. `encryption_key`'s argument is now `String?` with a `nil` default (it was `"./.encryption_key"`). `EncryptionKeyMissing.new` also takes an `Array(String)` of paths.

## Why
The maintainer decided on 2026-12-16 (through the dispatcher, consistent with the #2129 direction) that one variable should locate both the settings and their key. Before this, a service started outside the application root with `AMBER_ROOT` set found its `.production.enc` but not its `.encryption_key`, and stopped with `EncryptionKeyMissing` unless it also set `AMBER_ENCRYPTION_KEY` (the review of #2228 found this). The working-directory file stays as the fallback so an application started in its root behaves as before.

A file that exists but holds no usable key stops startup instead of falling through: the operator put that file there, and reading a different key would decrypt with a key they did not choose, or fail later with a decryption error that names neither file.

## Evidence
- `spec/amber/support/file_encryptor_spec.cr` ".list_of_key_file_paths" and ".encryption_key under AMBER_ROOT": the order, the fallback, the variable over both files, both files named when neither exists, a blank or 31-byte root key refused naming the root file even with a working-directory key present, and an explicit file read alone.
- `spec/amber/environment/missing_file_spec.cr` "decrypts the root's .production.enc with the root's .encryption_key when started elsewhere (#2229)": a child process started in another directory, with no `AMBER_ENCRYPTION_KEY`, loads the root's encrypted settings.

## Rejected
- Looking the key up next to an assigned `Amber.path`: the configuration directory and the key file have different homes (`config/environments/` and the root), and `Amber.path` may point anywhere.
- Falling through a blank or short key file to the next one: it hides a broken file the operator placed.

## What would change it
A layout that keeps the key file somewhere other than the application root, recorded with the variable or setting that names it.
