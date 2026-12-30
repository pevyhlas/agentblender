# Optional settings

Optional unset values use the defaults. Engineering policy lives in the constitution.

## Configuration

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

The native review gate (`check-review.sh --pr`) is not configured: it needs trusted
`review-host`, `review-publishers` and `review-owner` entries naming separate reviewer
identities, which is an owner decision. Until then reviewer verdicts are recorded as PR comments.
