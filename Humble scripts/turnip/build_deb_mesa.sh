#!/bin/bash
set -e

source /etc/os-release

# 1. Configure arm64 source repositories safely without overwriting sources.list
HOST="ports.ubuntu.com"
PATH_DIR="ubuntu-ports"
echo "deb-src http://${HOST}/${PATH_DIR} ${UBUNTU_CODENAME} main restricted universe multiverse" > /etc/apt/sources.list.d/mesa-src.list

apt-get update
apt-get upgrade -y
apt-get build-dep -y mesa
apt-get remove -y meson

# 2. Install build tools, dependencies, and newer Meson/Ninja via pip
apt-get install -y make cmake git wget python3-pip vulkan-tools mesa-utils libunwind-dev \
  zlib1g-dev libexpat1-dev libdrm-dev libx11-dev libx11-xcb-dev libxext-dev libxdamage-dev \
  libxcb-glx0-dev libxcb-dri2-0-dev libxcb-dri3-dev libxcb-shm0-dev libxcb-present-dev \
  libxshmfence-dev libxxf86vm-dev libxrandr-dev libwayland-dev wayland-protocols libwayland-egl-backend-dev

python3 -m pip install --upgrade --ignore-installed pip meson ninja
rm -f /usr/local/bin/meson
printf '#!/bin/sh\nexec python3 -m mesonbuild.mesonmain "$@"\n' > /usr/local/bin/meson
chmod +x /usr/local/bin/meson
hash -r

# 3. Build glslang >= 12.2 (required by modern Mesa on Ubuntu 22.04 Jammy)
if [ ! -f /usr/local/bin/glslangValidator ]; then
  rm -rf /tmp/glslang
  git clone --depth 1 --branch 14.3.0 https://github.com /tmp/glslang
  cmake -B /tmp/glslang/build -S /tmp/glslang -DCMAKE_BUILD_TYPE=Release -DENABLE_OPT=OFF -DCMAKE_INSTALL_PREFIX=/usr/local
  cmake --build /tmp/glslang/build -j 2
  cmake --install /tmp/glslang/build
  rm -rf /tmp/glslang
fi

# 4. Download Mesa
BUILD_PREFIX=~/Documents
MESA_PREFIX=${BUILD_PREFIX}/mesa-main

mkdir -p "${BUILD_PREFIX}"
wget --continue --directory-prefix "${BUILD_PREFIX}" https://gitlab.freedesktop.org/mesa/mesa/-/archive/main/mesa-main.tar.gz
tar -xf "${BUILD_PREFIX}/mesa-main.tar.gz" --directory "${BUILD_PREFIX}"

# Set version and output directory variables
MESA_VER=$(cat "${MESA_PREFIX}/VERSION")
DATE=$(date +"%F" | sed 's/-//g')
PKG_VER="${MESA_VER}-${DATE}"
MESA_64="${BUILD_PREFIX}/mesa-vulkan-kgsl_${PKG_VER}-${UBUNTU_CODENAME}_arm64"

# 5. Configure and compile Mesa (Turnip KGSL + Zink)
cd "${MESA_PREFIX}"
rm -rf build64/ "${MESA_64}"

meson setup build64/ \
  --prefix=/usr \
  --libdir=lib/aarch64-linux-gnu \
  -Dplatforms=x11 \
  -Dgallium-drivers=freedreno,zink \
  -Dvulkan-drivers=freedreno \
  -Dfreedreno-kmds=kgsl,msm \
  -Dbuildtype=release \
  -Db_lto=false \
  -Db_ndebug=true \
  -Dglx=dri \
  -Degl=enabled \
  -Dgles1=enabled \
  -Dgles2=enabled \
  -Dopengl=true \
  -Dglvnd=enabled \
  -Dlibunwind=enabled \
  -Dmicrosoft-clc=disabled \
  -Dvalgrind=disabled

meson compile -C build64/ -j 1
meson install -C build64/ --destdir "${MESA_64}"

# 6. Package into unified .deb with versioned Provides/Replaces/Conflicts
cd "${BUILD_PREFIX}"

apt-get remove -y mesa-vulkan-drivers:arm64 || true
apt-get download mesa-vulkan-drivers:arm64
mkdir -p "${MESA_64}/DEBIAN"
dpkg-deb -e mesa-vulkan-drivers_*_arm64.deb "${MESA_64}/DEBIAN/"

sed -i "3s/.*/Version: ${PKG_VER}/" "${MESA_64}/DEBIAN/control"

PKG_CONFLICTS="libegl-mesa0, libgl1-mesa-dri, libglx-mesa0, libgbm1"
PKG_PROVIDES="libegl-mesa0 (= ${PKG_VER}), libgl1-mesa-dri (= ${PKG_VER}), libglx-mesa0 (= ${PKG_VER}), libgbm1 (= ${PKG_VER})"

sed -i "s/^Provides: .*/&, ${PKG_PROVIDES}/" "${MESA_64}/DEBIAN/control"
printf "Replaces: %s\nConflicts: %s\n" \
  "$PKG_CONFLICTS" "$PKG_CONFLICTS" \
  >> "${MESA_64}/DEBIAN/control"

rm -f mesa-vulkan-drivers_*_arm64.deb
rm -f "${MESA_64}/DEBIAN/md5sums" "${MESA_64}/DEBIAN/triggers"
rm -rf "${MESA_64}/usr/share/drirc.d"

dpkg-deb --build --root-owner-group "${MESA_64}"
dpkg -i "${MESA_64}.deb"
dpkg --configure -a
apt-mark hold mesa-vulkan-drivers
