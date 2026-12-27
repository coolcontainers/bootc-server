# container image build vars

registry := env("BUILD_REGISTRY", "localhost")
image := env("BUILD_IMAGE", "bootc-server")

branch := env("BUILD_BRANCH", "45")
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
                --output-name="disk.img" \
                --progress=verbose \
                raw

iso-build *ARGS:
    buildah bud \
        --layers=true \
        --build-arg="TARGET_IMAGE={{registry}}/{{image}}:{{tag}}" \
        {{ARGS}} \
        -f installer/Containerfile \
        -t "localhost/installer" \
        "./installer"

iso-disk *ARGS:
    mkdir -p ./output
    podman run \
        --rm -it --privileged \
        --security-opt=label=disable \
        -v /var/lib/containers/storage:/var/lib/containers/storage \
        -v ./output:/output \
        ghcr.io/osbuild/image-builder:latest \
            build \
                --bootc-ref="localhost/installer" \
                --bootc-default-fs=btrfs \
                --output-dir=/output \
                --output-name="installer.iso" \
                --progress=verbose \
                generic-iso

rpi-firmware:
    #!/usr/bin/env bash
    set -xeuo pipefail

    mkdir -p output/mnt/boot
    trap "rm -r output/mnt" EXIT

    diskdev=$(losetup --find --show --partscan --sector-size 512 output/disk.img)
    trap "losetup -d ${diskdev}; rm -r output/mnt" EXIT

    mount ${diskdev}p2 output/mnt/boot
    trap "umount -R output/mnt/boot && rm -r output/mnt && losetup -d ${diskdev}" EXIT
    mount ${diskdev}p1 output/mnt/boot/efi

    dldir=$(mktemp -d)
    dnf download \
        --resolve \
        --releasever={{branch}} \
        --forcearch=aarch64 \
        --destdir=${dldir} \
            uboot-images-armv8 \
            bcm2711-firmware \
            bcm283x-firmware \
            bcm283x-overlays

    for rpm in ${dldir}/*rpm; do rpm2cpio $rpm | cpio -idv -D output/mnt/; done
    mv output/mnt/usr/share/uboot/rpi_arm64/u-boot.bin output/mnt/boot/efi/rpi-u-boot.bin
    rm -r "${dldir}"

clean:
    rm -r ./output
