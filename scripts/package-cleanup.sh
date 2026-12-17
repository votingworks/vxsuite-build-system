#!/usr/bin/env bash

DEBIAN_FRONTEND=noninteractive sudo apt-get autoremove -y
DEBIAN_FRONTEND=noninteractive sudo apt-get clean
DEBIAN_FRONTEND=noninteractive sudo rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

exit 0
