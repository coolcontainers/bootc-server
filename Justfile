# container image build vars

registry := env("BUILD_REGISTRY", "localhost")
image := env("BUILD_IMAGE", "bootc-server")

branch := env("BUILD_BRANCH", "44")
tag := env("BUILD_TAG", branch)

base := env("BUILD_BASE", "quay.io/fedora/fedora-bootc:" + branch)

profile := env("BUILD_PROFILE", "proxy")

[private]
pull-image name:
    #!/usr/bin/env bash
    set -xeuo pipefail

    # retry 3 times
    n=0
    until [ "$n" -ge 3 ]; do
        podman pull {{name}} && break
        n=$((n+1))
        sleep 10
    done

    if [ "$n" -ge 3 ]; then
        exit 1
    fi

[private]
pull-container *ARGS:
    #!/usr/bin/env bash
    set -xeuo pipefail

    if skopeo inspect docker://{{registry}}/{{image}}:{{tag}} >/dev/null 2>&1; then
        just pull-image {{registry}}/{{image}}:{{tag}}
    else
        just pull-image {{base}}
        podman tag {{base}} {{registry}}/{{image}}:{{tag}}
    fi


[parallel]
pull: (pull-image base) (pull-image 'quay.io/coreos/chunkah') pull-container

build *ARGS:
    buildah bud \
        --layers=true \
        --skip-unused-stages=false \
        --build-arg="CHUNKAH_CONFIG_STR=$(podman inspect {{registry}}/{{image}}:{{tag}})" \
        --build-arg="BUILD_PROFILE={{profile}}" \
        -v=$(pwd):/run/src \
        --security-opt=label=disable \
        {{ARGS}} \
        -t "{{registry}}/{{image}}:{{tag}}" \
        "."
    [ -d out ] && rm -r out/

sign digest:
    cosign sign -y --new-bundle-format=false --use-signing-config=false --key env://SIGNING_KEY "{{registry}}/{{image}}@{{digest}}"

prepare_interactive:
    cp ./anaconda-interactive.toml "{{bib_config}}"

prepare_unattended username password pubkey:
    cp ./anaconda-unattended.toml.in "{{bib_config}}"
    sed -i 's/@USERNAME@/{{username}}/' "{{bib_config}}"
    sed -i 's/@PASSWORD@/{{password}}/' "{{bib_config}}"
    sed -i 's#@PUBKEY@#{{pubkey}}#' "{{bib_config}}"

disk *ARGS:
    mkdir -p ./output
    podman run \
        --rm -it --privileged \
        --security-opt=label=disable \
        -v /var/lib/containers/storage:/var/lib/containers/storage \
        -v ./output:/output \
        -v ./profiles/{{profile}}/image-builder/blueprint.toml:/blueprint.toml \
        ghcr.io/osbuild/image-builder:latest \
            build \
                --bootc-ref={{registry}}/{{image}}:{{tag}} \
                --blueprint=/blueprint.toml \
                --output-dir=/output \
                --output-name='disk.img' \
                --progress=verbose \
                raw

clean:
    rm -r ./output
    rm "{{bib_config}}"
