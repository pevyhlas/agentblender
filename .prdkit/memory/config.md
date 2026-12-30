# Optional settings

Optional unset values use the defaults. Engineering policy lives in the constitution.

## Configuration
- review-host: github
- review-publishers: bot:359838583
- review-owner: user:115473806

- adoption-manifest-sha256: 2500ce063f0f4c3a07a0419cbe5610a168d7809040b81b4055486cd1e412f333

## Meaning

Product-Kit v3.1.5 (source commit `2ffad1d81364c12d794fff18b7b52f96157c1c9e`) is
vendored in copy mode under `.prdkit/` (see `.prdkit/.manifest`); there is
no kit submodule, so a clone needs no access to the kit source. `.prdkit/scripts/bash/check-adoption.sh`
runs as a CI step and verifies the manifest against `adoption-manifest-sha256` and the installed
command surface. `adoption-pin` is intentionally unset: it checks a tracked kit gitlink, which this
repo does not have. To bump the kit, clone https://github.com/pevyhlas/product-kit at the new
tag into the gitignored `.product-kit/`, run `bash .product-kit/scripts/init.sh --upgrade`, then
update `adoption-manifest-sha256` and the version above in the same commit.

The independent publisher is `pevyhlas-agents-reviews[bot]`. The owner is `pevyhlas`.
The maker `pevyhlas-agents[bot]` cannot supply either verdict. See the constitution
for the project rule on PR comments. Product-Kit itself reads submitted reviews only.
