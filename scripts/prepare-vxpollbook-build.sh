#!/usr/bin/env bash

if [[ $EUID -eq 0 ]]; then
  echo "ERROR: This script should not be run via sudo."
  exit 1
fi

set -euo pipefail

debian_major_version=$(cat /etc/debian_version | cut -d'.' -f1)
local_user=`logname`
local_user_home_dir=$( getent passwd "${local_user}" | cut -d: -f6 )
vxsuite_build_system_dir="${local_user_home_dir}/code/vxsuite-build-system"
vxsuite_complete_system_dir="${local_user_home_dir}/code/vxsuite-complete-system"
kiosk_browser_dir="${local_user_home_dir}/code/kiosk-browser"
vxsuite_dir="${local_user_home_dir}/code/vxsuite"

ansible_inventory=$1

if [[ ! -d ${vxsuite_build_system_dir}/inventories/${ansible_inventory} ]]; then
  echo "ERROR: The $ansible_inventory inventory could not be found."
  echo "You can find a list of inventories in: ${vxsuite_build_system_dir}/inventories"
  exit 1
fi

if [[ ! -d $vxsuite_build_system_dir ]]; then
  echo "ERROR: vxsuite-build-system could not be found."
  exit 1
fi

if [[ ! -f .virtualenv/ansible/bin/activate ]]; then
  echo "Installing Ansible..."
  cd $vxsuite_build_system_dir
  sudo ./scripts/tb-install-ansible.sh online
  echo "Ansible installation is complete."
fi

cd $vxsuite_build_system_dir

if [[ "$debian_major_version" == "12" ]]; then
  source .virtualenv/ansible/bin/activate
fi

# Ensure sudo credentials haven't expired
sudo -n true 2>/dev/null || sudo -v

echo "Run vxpollbook playbook. This will take several minutes."
sleep 5
ansible-playbook -i inventories/${ansible_inventory} playbooks/trusted_build/pollbook_build.yaml

echo "Initialize TPM submodules."
sleep 5
pushd $vxsuite_complete_system_dir
git submodule update --init tpm2-software/
popd

ansible-playbook -i inventories/${ansible_inventory} playbooks/trusted_build/tpm.yaml

if [[ ! -d $kiosk_browser_dir ]]; then
  echo "ERROR: kiosk-browser directory could not be found."
  exit 1
fi

echo "Build kiosk-browser"
sleep 5
sudo -n true 2>/dev/null || sudo -v
cd $kiosk_browser_dir
make install
make build
sudo dpkg -i dist/kiosk-browser_*.deb

echo "Build VxPollbook"
sleep 5
sudo -n true 2>/dev/null || sudo -v
# Make sure cargo is available in case it hasn't been sourced yet
export PATH="${local_user_home_dir}/.cargo/bin:${PATH}"
cd "${vxsuite_dir}"
pnpm install --frozen-lockfile
# `cargo fetch --locked` stops the build if a Cargo.lock is out of date.
pnpm --recursive install:rust-addon
build_root="${local_user_home_dir}/build"
  (
    set -euo pipefail

    # turbo builds the backend's workspace dependencies first, including the
    # barcode scanner daemon.
    pnpm exec turbo run build:self \
      --filter=./apps/pollbook/frontend \
      --filter=./apps/pollbook/backend

    # Builds copy the Rust binaries the app runs into their package's build/
    # directory, so cargo's target/ directories hold only intermediates.
    find -H "${vxsuite_dir}" -name node_modules -prune \
      -o -type d \( -name target -o -name .turbo \) -prune -exec rm -rf {} +

    rm -rf "${build_root}"
    mkdir -p "${build_root}"
    cp -rp \
      "${vxsuite_build_system_dir}/scripts/pollbook-files/run-vxpollbook.sh" \
      "${vxsuite_complete_system_dir}/run-scripts/run-kiosk-browser.sh" \
      "${vxsuite_complete_system_dir}/run-scripts/run-kiosk-browser-forever-and-log.sh" \
      "${vxsuite_complete_system_dir}/config" \
      "${vxsuite_complete_system_dir}/app-scripts" \
      "${vxsuite_complete_system_dir}/setup-scripts/setup-logging.sh" \
      "${build_root}"
    # setup-pollbook-machine.sh replaces this with a copy of the repo
    ln -s "${vxsuite_dir}" "${build_root}/vxpollbook"
  )

# This runs as the very last step since it locks the network down
# to only loopback and mesh traffic
cd $vxsuite_build_system_dir
sudo -n true 2>/dev/null || sudo -v
ansible-playbook -i inventories/${ansible_inventory} playbooks/trusted_build/pollbook_firewalld.yaml

ansible-playbook -i inventories/${ansible_inventory} playbooks/trusted_build/post_build_config.yaml
exit 0
