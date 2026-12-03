#!/usr/bin/env bash

# usage: ./tb-create-offline-vm.sh [vm_to_clone] [vm_to_create]
# Defaults to cloning "online" to "offline".

vm_to_clone="${1:-online}"
vm_to_create="${2:-offline}"

echo "Attempting to clone ${vm_to_clone} to the ${vm_to_create} VM..."

set -euo pipefail

debian_major_version=$(cat /etc/debian_version | cut -d'.' -f1)
local_user=`logname`
local_user_home_dir=$( getent passwd "${local_user}" | cut -d: -f6 )
vxsuite_build_system_dir="${local_user_home_dir}/code/vxsuite-build-system"

if [[ ! -d $vxsuite_build_system_dir ]]; then
  echo "ERROR: vxsuite-build-system could not be found."
  exit 1
fi

if [[ ! -f .virtualenv/ansible/bin/activate ]]; then
  echo "Installing Ansible..."
  cd $vxsuite_build_system_dir
  sudo ./scripts/tb-install-ansible.sh
  echo "Ansible installation is complete."
fi

cd $vxsuite_build_system_dir

if [[ "$debian_major_version" == "12" ]]; then
  source .virtualenv/ansible/bin/activate
fi

# Ensure sudo credentials haven't expired
sudo -n true 2>/dev/null || sudo -v

sleep 5
ansible-playbook playbooks/virtmanager/create-offline-clone.yaml -e "vm_to_clone=${vm_to_clone}" -e "vm_to_create=${vm_to_create}"

exit 0
