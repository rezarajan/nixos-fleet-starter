# This fleet's additions to the installer: a provider without DHCP, say.
{ boot.kernelParams = [ "fleet-test-installer" ]; }
