#!/usr/bin/env bash

if [[ $EUID -eq 0 ]]; then
  echo "ERROR: This script should not be run via sudo."
  exit 1
fi

set -euo pipefail

debian_major_version=$(cat /etc/debian_version | cut -d'.' -f1)
local_user=$(logname 2>/dev/null || whoami)
local_user_home_dir=$( getent passwd "${local_user}" | cut -d: -f6 )
vxsuite_build_system_dir="${local_user_home_dir}/code/vxsuite-build-system"
vxsuite_complete_system_dir="${local_user_home_dir}/code/vxsuite-complete-system"
vxsuite_dir="${local_user_home_dir}/code/vxsuite"

if [[ ! -d $vxsuite_build_system_dir ]]; then
  echo "ERROR: vxsuite-build-system could not be found."
  exit 1
fi

if [[ ! -d $vxsuite_complete_system_dir ]]; then
  echo "ERROR: vxsuite-complete-system could not be found."
  exit 1
fi

ansible_inventory=$1

if [[ ! -d ${vxsuite_build_system_dir}/inventories/${ansible_inventory} ]]; then
  echo "ERROR: The $ansible_inventory inventory could not be found."
  echo "You can find a list of inventories in: ${vxsuite_build_system_dir}/inventories"
  exit 1
fi

hwta=false
if [[ "${2:-}" == "--hwta" ]]; then
  echo "Building hardware test apps rather than standard apps"
  hwta=true
fi

if [[ "${hwta}" == "true" ]]; then
  if grep -q '^REACT_APP_VX_ENABLE_HARDWARE_TEST_APP=FALSE$' "${vxsuite_dir}/.env"; then
    sed -i 's/^REACT_APP_VX_ENABLE_HARDWARE_TEST_APP=FALSE$/REACT_APP_VX_ENABLE_HARDWARE_TEST_APP=TRUE/' "${vxsuite_dir}/.env"
  elif ! grep -q '^REACT_APP_VX_ENABLE_HARDWARE_TEST_APP=TRUE$' "${vxsuite_dir}/.env"; then
    echo "REACT_APP_VX_ENABLE_HARDWARE_TEST_APP=TRUE" >> "${vxsuite_dir}/.env"
  fi
fi

if [[ ! -f .virtualenv/ansible/bin/activate ]]; then
  echo "Installing Ansible..."
  cd $vxsuite_build_system_dir
  sudo ./scripts/tb-install-ansible.sh offline
  echo "Ansible installation is complete."
fi

echo "Run offline_build playbook. This will take several minutes."
sleep 5
cd $vxsuite_build_system_dir

if [[ "$debian_major_version" == "12" ]]; then
  source .virtualenv/ansible/bin/activate
fi

# Ensure sudo credentials haven't expired
sudo -n true 2>/dev/null || sudo -v

ansible-playbook -i inventories/${ansible_inventory} playbooks/trusted_build/offline_build.yaml --skip-tags online

echo "Run tb-build.sh in build-system. This will take several minutes."
sleep 5
cd $vxsuite_build_system_dir
./scripts/tb-build.sh admin central-scan mark mark-scan print scan

# Run shared post build config steps
cd $vxsuite_build_system_dir
ansible-playbook -i inventories/${ansible_inventory} playbooks/trusted_build/post_build_config.yaml

# Lock the network down as the final step
ansible-playbook -i inventories/${ansible_inventory} playbooks/trusted_build/firewalld.yaml

echo "The offline build phase is complete."
echo "Depending on your needs, clone this VM and run setup-machine OR"
echo "run setup-machine in this VM, understanding it is destructive."
echo ""

exit 0
