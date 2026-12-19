# Security policy

Finance handles bank credentials and financial data, so security reports are
taken seriously.

## Reporting a vulnerability

Please do **not** open a public issue. Instead, open a
[confidential issue](https://gitlab.com/elixir7442752/finance/-/issues/new?issue[confidential]=true)
(check "This issue is confidential"), which only the maintainers can see.

Include what you found, how to reproduce it and which version or commit you
tested. Never include real credentials, PINs, TANs or account data.

You can expect a first answer within a week. Once a fix is released, the issue
can be made public, with credit to you if you like.

## Supported versions

Security fixes go into `main` and the next release. Older releases are not
patched.

## Scope

In scope are this repository's code, the FinTS library in `apps/fints`, the
Docker image and the macOS app. Problems in a bank's own FinTS server or in
third-party services belong to their operators.
