#!/usr/bin/env bash

# usage: ./tb-clone-images.sh <inventory> [vm_name]...
# Clones the inventory's base VM to each named VM, or to the inventory's
# cloned_images (usually just "online") if none are given.

if [[ $EUID -eq 0 ]]; then
  echo "ERROR: This script should not be run via sudo."
  exit 1
fi

set -euo pipefail

ansible_inventory=$1
shift
vm_names=("$@")
debian_major_version=$(cat /etc/debian_version | cut -d'.' -f1)
local_user=`logname`
local_user_home_dir=$( getent passwd "${local_user}" | cut -d: -f6 )
vxsuite_build_system_dir="${local_user_home_dir}/code/vxsuite-build-system"
vxsuite_complete_system_dir="${local_user_home_dir}/code/vxsuite-complete-system"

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
  sudo ./scripts/tb-install-ansible.sh
  echo "Ansible installation is complete."
fi

cd $vxsuite_build_system_dir

if [[ "$debian_major_version" == "12" ]]; then
  source .virtualenv/ansible/bin/activate
fi

# Ensure sudo credentials haven't expired
sudo -n true 2>/dev/null || sudo -v

echo "Clone image(s)"
sleep 5
extra_vars=()
if [[ ${#vm_names[@]} -gt 0 ]]; then
  cloned_images_json=$(printf '"%s",' "${vm_names[@]}")
  extra_vars=(-e "{\"cloned_images\": [${cloned_images_json%,}]}")
fi
ansible-playbook -i inventories/${ansible_inventory} playbooks/virtmanager/clone-base-vm.yaml "${extra_vars[@]}"

exit 0
