# Optional settings

Optional unset values use the defaults. Engineering policy lives in the constitution.

## Configuration
- review-host: github
- review-publishers: bot:359838583
- review-owner: user:115473806

- adoption-manifest-sha256: 5d9d379632a361d26f5f3a630632603f702ab303b56bde62590bcbaf5f6fd390

## Meaning

Product-Kit v3.14.1 (source commit `4a964bb8e5e71477cca5e2627027fc2f93af561f`) is
vendored in copy mode under `.prdkit/` (see `.prdkit/.manifest`); there is
no kit submodule, so a clone needs no access to the kit source. `.prdkit/scripts/bash/check-adoption.sh`
runs as a CI step and verifies the manifest against `adoption-manifest-sha256` and the installed
command surface. `adoption-pin` is intentionally unset: it checks a tracked kit gitlink, which this
repo does not have. To bump the kit, clone https://github.com/pevyhlas/product-kit at the new
tag into the gitignored `.product-kit/`, preview with `bash .product-kit/scripts/init.sh --check`,
then run `bash .product-kit/scripts/init.sh --upgrade --copy` from a clean checkout.
Update `adoption-manifest-sha256`, the source revision and notices in the same commit.

The independent publisher is `pevyhlas-agents-reviews[bot]`. The owner is `pevyhlas`.
The maker `pevyhlas-agents[bot]` cannot supply either verdict. See the constitution
for the project rule on PR comments. Product-Kit itself reads submitted reviews only.
