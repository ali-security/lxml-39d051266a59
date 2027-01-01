#!/bin/bash
#
# Called inside the manylinux image
echo "Started $0 $@"

set -e -x
REQUIREMENTS=/io/requirements.txt
[ -n "$WHEELHOUSE" ] || WHEELHOUSE=wheelhouse
SDIST=$1
PACKAGE=$(basename ${SDIST%-*})
SDIST_PREFIX=$(basename ${SDIST%%.tar.gz})
[ -z "$PYTHON_BUILD_VERSION" ] && PYTHON_BUILD_VERSION="*"

build_wheel() {
    pybin="$1"
    source="$2"
    [ -n "$source" ] || source=/io

    env STATIC_DEPS=true \
        RUN_TESTS=true \
        LDFLAGS="$LDFLAGS -fPIC" \
        CFLAGS="$CFLAGS -fPIC" \
        ACLOCAL_PATH=/usr/share/aclocal/ \
        ${pybin}/pip \
            wheel \
            "$source" \
            -w /io/$WHEELHOUSE
}

run_tests() {
    # Install packages and test
    for PYBIN in /opt/python/${PYTHON_BUILD_VERSION}/bin/; do
        ${PYBIN}/python -m pip install $PACKAGE --no-index -f /io/$WHEELHOUSE || exit 1

        # check import as a quick test
        (cd $HOME; ${PYBIN}/python -c 'import lxml.etree, lxml.objectify')
    done
}

prepare_system() {
    #yum install -y zlib-devel
    #rm -fr /opt/python/cp34-*
    if [ -n "$PYPY_RELEASE" ]; then
        # Seal: replace the image's PyPy with the release the image shipped when 4.8.0 was
        # built (only ':latest' of the archived manylinux_2_24_i686 image survives; its
        # PyPy 3.7 7.3.9 names extensions '.pypy37-pp73-x86-linux-gnu.so' instead of '-i686-').
        for pyver in 3.7 3.8; do
            tag=pp${pyver/./}-pypy${pyver/./}_pp73
            [ -e /opt/python/$tag ] || continue
            arch=$([ "$(/opt/python/$tag/bin/python -c 'import struct; print(struct.calcsize("P") * 8)')" == "64" ] && echo linux64 || echo linux32)
            curl -fsSL --retry 5 -o /tmp/pypy.tar.bz2 \
                https://downloads.python.org/pypy/pypy${pyver}-v${PYPY_RELEASE}-${arch}.tar.bz2
            tar -xjf /tmp/pypy.tar.bz2 -C /opt/_internal
            rm -f /tmp/pypy.tar.bz2
            rm -rf /opt/python/$tag
            ln -s /opt/_internal/pypy${pyver}-v${PYPY_RELEASE}-${arch} /opt/python/$tag
            /opt/python/$tag/bin/python -m ensurepip
            # the PyPy tarball's ensurepip puts no 'pip' script into bin/, which build_wheel() calls
            [ -e /opt/python/$tag/bin/pip ] || {
                printf '#!/bin/sh\nexec "$(dirname "$0")/python" -m pip "$@"\n' > /opt/python/$tag/bin/pip
                chmod +x /opt/python/$tag/bin/pip
            }
            /opt/python/$tag/bin/python -VV
        done
    fi
    echo "Python versions found: $(cd /opt/python && echo cp* | sed -e 's|[^ ]*-||g')"
    ${CC:-gcc} --version
}

build_wheels() {
    # Compile wheels for all python versions
    test -e "$SDIST" && source="$SDIST" || source=
    FIRST=
    SECOND=
    THIRD=
    for PYBIN in /opt/python/${PYTHON_BUILD_VERSION}/bin; do
        # Install build requirements if we need them and file exists
        test -n "$source" -o ! -e "$REQUIREMENTS" \
            || ${PYBIN}/python -m pip install -r "$REQUIREMENTS"

        # Seal: the released wheels carry "Generator: bdist_wheel (0.37.1)" and the
        # release-era setuptools metadata ("Platform: UNKNOWN")
        ${PYBIN}/python -m pip install "wheel==0.37.1" "setuptools<=60.9.3"

        echo "Starting build with $($PYBIN/python -V)"
        build_wheel "$PYBIN" "$source" &
        THIRD=$!

        [ -z "$FIRST" ] || wait ${FIRST}
        if [ "$(uname -m)" == "aarch64" ]; then FIRST=$THIRD; else FIRST=$SECOND; fi
        SECOND=$THIRD
    done
    wait || exit 1
}

repair_wheels() {
    # Bundle external shared libraries into the wheels
    for whl in /io/$WHEELHOUSE/${SDIST_PREFIX}-*.whl; do
        auditwheel repair $whl -w /io/$WHEELHOUSE || exit 1
    done
}

show_wheels() {
    ls -l /io/$WHEELHOUSE/${SDIST_PREFIX}-*.whl
}

prepare_system
build_wheels
repair_wheels
run_tests
show_wheels
