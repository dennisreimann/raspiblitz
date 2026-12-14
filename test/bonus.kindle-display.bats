#!/usr/bin/env bats

# integration tests for kindle-display install/update/uninstall
# based on the bonus.postgresql tests pattern
# runs as root: sudo bats ./bonus.kindle-display.bats

# unconditional cleanup after every test: bats aborts a test at the first
# failing assertion, so in-test cleanup lines may never be reached
teardown() {
  if [ -f /usr/bin/npm.real ]; then
    sudo mv /usr/bin/npm.real /usr/bin/npm
  fi
  # undo any Tor/Mempool systemd simulations a test patched into the copy
  sudo cp -a ../home.admin/config.scripts/bonus.kindle-display.sh /home/admin/config.scripts/bonus.kindle-display.sh
  if ! grep -q "^SHA256=8e6f22f6a8728172703502cd7b1b078c4ae388c9b222347167467dbb02da4647" "/home/admin/config.scripts/bonus.kindle-display.sh" 2>/dev/null; then
    sudo sed -i "s/^SHA256=.*/SHA256=8e6f22f6a8728172703502cd7b1b078c4ae388c9b222347167467dbb02da4647/" /home/admin/config.scripts/bonus.kindle-display.sh
  fi
  sudo sh -c 'rm -f /home/kindledisplay/v*.tar.gz'
  # the enable/timer-failure simulations leave a systemctl wrapper behind on abort
  sudo rm -f /usr/local/sbin/systemctl
}

# builds a real 0.5.x-style installation: current app tree in place, legacy
# kindle-display.service + /etc/cron.d/kindle-display, no new units,
# package.json faked to 0.5.3
buildLegacyFixture() {
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 0 ]
  sudo systemctl stop kindle-display-server.service kindle-display-update.timer
  sudo systemctl disable kindle-display-server.service kindle-display-update.timer
  sudo rm -f /etc/systemd/system/kindle-display-server.service /etc/systemd/system/kindle-display-update.service /etc/systemd/system/kindle-display-update.timer
  sudo systemctl daemon-reload
  sudo sh -c 'printf "[Unit]\nDescription=Kindle Display legacy\n\n[Service]\nType=simple\nExecStart=/bin/sleep 600\n" > /etc/systemd/system/kindle-display.service'
  sudo sh -c 'printf "*/5 * * * * kindledisplay /home/kindledisplay/kindle-display/server/cron.sh\n" > /etc/cron.d/kindle-display'
  sudo sed -i 's/"version": ".*"/"version": "0.5.3"/' /home/kindledisplay/kindle-display/server/package.json
}

# asserts a failed update rolled back to the pre-update 0.5.x state
assertLegacyRolledBack() {
  # legacy service and cron entry running again
  [ -f /etc/systemd/system/kindle-display.service ]
  [ "$(sudo systemctl is-active kindle-display.service)" = "active" ]
  [ -f /etc/cron.d/kindle-display ]
  [ ! -f /etc/cron.d/kindle-display.migrated ]
  # previous app tree and config restored, no rollback copy left behind
  grep -q '"version": "0.5.3"' /home/kindledisplay/kindle-display/server/package.json
  [ ! -d /home/kindledisplay/kindle-display-backup ]
  [ ! -f /mnt/hdd/app-data/kindle-display/.env.backup ]
  # the units this update installed are gone
  [ ! -f /etc/systemd/system/kindle-display-server.service ]
  [ ! -f /etc/systemd/system/kindle-display-update.service ]
  [ ! -f /etc/systemd/system/kindle-display-update.timer ]
}

@test "Testbed preparation" {
  sudo apt-get install -y ufw pngcrush nodejs sudo wget
  sudo mkdir -p /mnt/hdd/app-data
  sudo touch /mnt/hdd/app-data/raspiblitz.conf
  sudo mkdir -p /home/admin
  sudo cp -a ../home.admin/. /home/admin/
  echo 'network=bitcoin' | sudo tee /home/admin/raspiblitz.info
  printf '#!/bin/bash\nif [ "$1" = "get" ]; then echo "state=ready"; fi\nexit 0\n' | sudo tee /home/admin/_cache.sh
  sudo chmod +x /home/admin/_cache.sh
}

@test "checksum mismatch aborts install" {
  # ensure clean state
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  # simulate a manipulated download by breaking the pinned checksum
  sudo sed -i "s/^SHA256=.*/SHA256=deadbeef/" /home/admin/config.scripts/bonus.kindle-display.sh
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "not matching SHA256 checksum"
  [ "$?" -eq 0 ]
  [ ! -f /etc/systemd/system/kindle-display-server.service ]
  sudo rm -rf /home/kindledisplay
  sudo userdel -rf kindledisplay 2>/dev/null || true
}

@test "npm install failure aborts before services" {
  # ensure clean state
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  # simulate a broken npm
  sudo mv /usr/bin/npm /usr/bin/npm.real
  printf '#!/bin/bash\nexit 1\n' | sudo tee /usr/bin/npm
  sudo chmod +x /usr/bin/npm
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "npm install did not run correctly"
  [ "$?" -eq 0 ]
  [ ! -f /etc/systemd/system/kindle-display-server.service ]
  sudo rm -rf /home/kindledisplay
  sudo userdel -rf kindledisplay 2>/dev/null || true
}

@test "fresh install succeeds" {
  # ensure clean state
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 0 ]
  # user and app dir
  run id kindledisplay
  [ "$status" -eq 0 ]
  [ -f /home/kindledisplay/kindle-display/server/package.json ]
  # config values (mempoolExplorer unset -> commented MEMPOOL_BASE_URL)
  [ -f /mnt/hdd/app-data/kindle-display/.env ]
  grep -q '^DISPLAY_SERVER_PORT=3030' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_RATE1="USD"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_RATE2="EUR"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_THEME="random"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^# MEMPOOL_BASE_URL' /mnt/hdd/app-data/kindle-display/.env
  # service units
  [ -f /etc/systemd/system/kindle-display-server.service ]
  [ -f /etc/systemd/system/kindle-display-update.service ]
  [ -f /etc/systemd/system/kindle-display-update.timer ]
  # firewall rule (ufw show added also lists rules while ufw is inactive)
  run sudo ufw show added
  [ $(echo "$output" | grep -c 'kindle-display HTTP') -gt 0 ]
  # blitz conf
  grep -q 'kindleDisplay=on' /mnt/hdd/app-data/raspiblitz.conf
  # service running
  [ "$(sudo systemctl is-active kindle-display-server.service)" = "active" ]
}

@test "update skips when current" {
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "ALREADY UPDATED"
  [ "$?" -eq 0 ]
  if echo "$output" | grep -q "# install .."; then
    echo "unexpected redownload happened"
    false
  fi
}

@test "upgrade keeps forced Tor without local Mempool when Tor is down" {
  # ensure clean state, then install the current version with Tor simulated off
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  sudo sed -i 's/is-active tor /is-active tor-sim-off /' /home/admin/config.scripts/bonus.kindle-display.sh
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 0 ]
  # a 0.5.3 fixture required Tor and carries a legacy RPC setting to drop
  sudo sh -c 'echo "DISPLAY_FORCE_TOR=true" >> /mnt/hdd/app-data/kindle-display/.env'
  sudo sh -c 'echo "DISPLAY_BITCOIN_RPC_USER=olduser" >> /mnt/hdd/app-data/kindle-display/.env'
  # fake an outdated installed version
  sudo sed -i 's/"version": ".*"/"version": "0.5.3"/' /home/kindledisplay/kindle-display/server/package.json
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "UPDATED"
  [ "$?" -eq 0 ]
  # the Tor requirement survives the migration and keeps failing closed:
  # no proxy line is written while Tor is down, so the next update run exits
  # instead of contacting mempool.space directly; legacy RPC creds are dropped
  grep -q '^DISPLAY_FORCE_TOR=true' /mnt/hdd/app-data/kindle-display/.env
  if grep -q '^DISPLAY_SOCKS_PROXY=' /mnt/hdd/app-data/kindle-display/.env; then
    echo "unexpected DISPLAY_SOCKS_PROXY without Tor"
    false
  fi
  if grep -q '^DISPLAY_BITCOIN_RPC_USER=' /mnt/hdd/app-data/kindle-display/.env; then
    echo "legacy DISPLAY_BITCOIN_RPC_USER was not dropped"
    false
  fi
  # known values kept, migration flow intact
  grep -q '^DISPLAY_RATE1="USD"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_RATE2="EUR"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_THEME="random"' /mnt/hdd/app-data/kindle-display/.env
  [ -f /mnt/hdd/app-data/kindle-display/.env.backup ]
  [ ! -d /home/kindledisplay/kindle-display-backup ]
  [ "$(sudo systemctl is-active kindle-display-server.service)" = "active" ]
}

@test "upgrade with local Mempool keeps required Tor" {
  # ensure clean state, then simulate local Mempool running and Tor available
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  echo 'mempoolExplorer=on' | sudo tee -a /mnt/hdd/app-data/raspiblitz.conf
  sudo sed -i 's/is-active mempool/is-active multi-user.target/' /home/admin/config.scripts/bonus.kindle-display.sh
  sudo sed -i 's/is-active tor /is-active multi-user.target /' /home/admin/config.scripts/bonus.kindle-display.sh
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 0 ]
  # fake an outdated installed version (the pre-update config already
  # carries DISPLAY_FORCE_TOR=true from the fresh install)
  sudo sed -i 's/"version": ".*"/"version": "0.5.3"/' /home/kindledisplay/kindle-display/server/package.json
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "UPDATED"
  [ "$?" -eq 0 ]
  # local Mempool is detected and the Tor requirement survives the migration
  grep -q '^MEMPOOL_BASE_URL="http://.*:4080"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_SOCKS_PROXY="127.0.0.1:9050"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_FORCE_TOR=true' /mnt/hdd/app-data/kindle-display/.env
}

@test "fresh install uses Tor when available" {
  # ensure clean state, then install with Tor simulated active
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  sudo sed -i 's/is-active tor /is-active multi-user.target /' /home/admin/config.scripts/bonus.kindle-display.sh
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 0 ]
  grep -q '^DISPLAY_SOCKS_PROXY="127.0.0.1:9050"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_FORCE_TOR=true' /mnt/hdd/app-data/kindle-display/.env
}

@test "fresh install without Tor stays direct" {
  # ensure clean state, then install with Tor simulated off
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  sudo sed -i 's/is-active tor /is-active tor-sim-off /' /home/admin/config.scripts/bonus.kindle-display.sh
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 0 ]
  grep -q '^# DISPLAY_SOCKS_PROXY="127.0.0.1:9050"' /mnt/hdd/app-data/kindle-display/.env
  grep -q '^DISPLAY_FORCE_TOR=false' /mnt/hdd/app-data/kindle-display/.env
}

@test "upgrade from a legacy 0.5.3 setup installs and verifies the new units" {
  buildLegacyFixture

  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "UPDATED"
  [ "$?" -eq 0 ]
  # new units exist, are enabled and the server is active
  [ -f /etc/systemd/system/kindle-display-server.service ]
  [ -f /etc/systemd/system/kindle-display-update.service ]
  [ -f /etc/systemd/system/kindle-display-update.timer ]
  [ "$(sudo systemctl is-active kindle-display-server.service)" = "active" ]
  [ "$(sudo systemctl is-enabled kindle-display-update.timer)" = "enabled" ]
  # legacy artifacts retired only after the verified success
  [ ! -f /etc/systemd/system/kindle-display.service ]
  [ ! -f /etc/cron.d/kindle-display ]
  [ ! -f /etc/cron.d/kindle-display.migrated ]
  [ ! -d /home/kindledisplay/kindle-display-backup ]
}

@test "legacy update rollback restores 0.5.x setup on checksum failure" {
  buildLegacyFixture
  sudo sed -i "s/^SHA256=.*/SHA256=deadbeef/" /home/admin/config.scripts/bonus.kindle-display.sh
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "not matching SHA256 checksum"
  assertLegacyRolledBack
  [ "$(sudo systemctl is-active kindle-display.service)" = "active" ]
}

@test "legacy update rollback restores 0.5.x setup on npm failure" {
  buildLegacyFixture
  sudo mv /usr/bin/npm /usr/bin/npm.real
  printf '#!/bin/bash\nexit 1\n' | sudo tee /usr/bin/npm
  sudo chmod +x /usr/bin/npm
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "npm install did not run correctly"
  assertLegacyRolledBack
}

@test "legacy update rollback restores 0.5.x setup on unit enable failure" {
  buildLegacyFixture
  # intercept sudo's systemctl (secure_path prefers /usr/local/sbin) so the
  # enable step fails while everything else keeps working
  printf '#!/bin/bash\nif [ "$1" = "enable" ]; then echo "enable refused"; exit 1; fi\nexec /usr/bin/systemctl "$@"\n' | sudo tee /usr/local/sbin/systemctl
  sudo chmod +x /usr/local/sbin/systemctl
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "service enable failed"
  assertLegacyRolledBack
  sudo rm -f /usr/local/sbin/systemctl
}

@test "legacy update rollback restores 0.5.x setup on health check failure" {
  buildLegacyFixture
  sudo mv /usr/bin/npm /usr/bin/npm.real
  printf '#!/bin/bash\nif [ "$1" = "start" ]; then exit 1; fi\nexec /usr/bin/npm.real "$@"\n' | sudo tee /usr/bin/npm
  sudo chmod +x /usr/bin/npm
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "service failed to start"
  assertLegacyRolledBack
}

@test "legacy update rollback restores 0.5.x setup on timer start failure" {
  buildLegacyFixture
  # intercept sudo's systemctl: pretend the timer cannot start
  printf '#!/bin/bash\nif [ "$1 $2" = "start kindle-display-update.timer" ]; then echo "timer start refused"; exit 1; fi\nexec /usr/bin/systemctl "$@"\n' | sudo tee /usr/local/sbin/systemctl
  sudo chmod +x /usr/local/sbin/systemctl
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "timer failed to start"
  assertLegacyRolledBack
  [ "$(sudo systemctl is-active kindle-display.service)" = "active" ]
  sudo rm -f /usr/local/sbin/systemctl
}

@test "uninstall removes everything" {
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  [ "$status" -eq 0 ]
  [ ! -f /etc/systemd/system/kindle-display-server.service ]
  [ ! -f /etc/systemd/system/kindle-display-update.service ]
  [ ! -f /etc/systemd/system/kindle-display-update.timer ]
  [ ! -f /mnt/hdd/app-data/kindle-display/.env ]
  run id kindledisplay
  [ "$status" -ne 0 ]
  [ ! -d /home/kindledisplay ]
  # firewall rule removed (ufw show added also lists rules while ufw is inactive)
  run sudo ufw show added
  [ $(echo "$output" | grep -c 'kindle-display HTTP') -eq 0 ]
  grep -q 'kindleDisplay=off' /mnt/hdd/app-data/raspiblitz.conf
  # idempotent
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "not installed"
  [ "$?" -eq 0 ]
}

@test "1.x update rollback restarts prior units on timer never activating" {
  # baseline 1.x install: units already in place, no legacy artifacts
  run /home/admin/config.scripts/bonus.kindle-display.sh on
  [ "$status" -eq 0 ]
  # intercept sudo's systemctl: the timer start "succeeds" but the timer
  # never reports active
  printf '#!/bin/bash\nif [ "$1 $2" = "start kindle-display-update.timer" ]; then exit 0; fi\nif [ "$1 $2" = "is-active kindle-display-update.timer" ]; then echo inactive; exit 3; fi\nexec /usr/bin/systemctl "$@"\n' | sudo tee /usr/local/sbin/systemctl
  sudo chmod +x /usr/local/sbin/systemctl
  sudo sed -i 's/"version": ".*"/"version": "0.5.3"/' /home/kindledisplay/kindle-display/server/package.json
  run /home/admin/config.scripts/bonus.kindle-display.sh update
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "failed to start"
  # rolled back: units still installed, previous app tree restored in place,
  # config restored from its backup, no rollback copy left behind
  [ -f /etc/systemd/system/kindle-display-server.service ]
  grep -q '"version": "0.5.3"' /home/kindledisplay/kindle-display/server/package.json
  [ ! -d /home/kindledisplay/kindle-display-backup ]
  grep -q '^DISPLAY_RATE1="USD"' /mnt/hdd/app-data/kindle-display/.env
  [ ! -f /mnt/hdd/app-data/kindle-display/.env.backup ]
  grep -q 'kindleDisplay=on' /mnt/hdd/app-data/raspiblitz.conf
  sudo rm -f /usr/local/sbin/systemctl
  run /home/admin/config.scripts/bonus.kindle-display.sh off
  sudo rm -rf /home/kindledisplay
  sudo userdel -rf kindledisplay 2>/dev/null || true
}

@test "health poll fails when the unit is missing" {
  sudo systemctl stop kindle-display-server.service 2>/dev/null || true
  sudo rm -f /etc/systemd/system/kindle-display-server.service
  sudo systemctl daemon-reload
  run sudo bash -c 'eval "$(sed -n "/^systemdPollServerHealth() {/,/^}/p" /home/admin/config.scripts/bonus.kindle-display.sh)"; systemdPollServerHealth'
  [ "$status" -eq 1 ]
}

@test "health poll fails when the unit never becomes active" {
  # a oneshot unit stays "activating" while ExecStart runs: the poll must
  # give up after its 20-second window instead of falling through to success
  sudo sh -c 'printf "[Unit]\nDescription=Kindle Display Server\n\n[Service]\nType=oneshot\nExecStart=/bin/sleep 600\n" > /etc/systemd/system/kindle-display-server.service'
  sudo systemctl daemon-reload
  sudo systemctl start kindle-display-server.service
  run sudo bash -c 'eval "$(sed -n "/^systemdPollServerHealth() {/,/^}/p" /home/admin/config.scripts/bonus.kindle-display.sh)"; systemdPollServerHealth'
  [ "$status" -eq 1 ]
  sudo systemctl stop kindle-display-server.service
  sudo rm -f /etc/systemd/system/kindle-display-server.service
  sudo systemctl daemon-reload
}

@test "Testbed cleanup" {
  sudo userdel -rf kindledisplay 2>/dev/null || true
  sudo rm -rf /home/kindledisplay
  sudo rm -rf /mnt/hdd/app-data/kindle-display
  sudo rm -f /etc/systemd/system/kindle-display-server.service
  sudo rm -f /etc/systemd/system/kindle-display-update.service
  sudo rm -f /etc/systemd/system/kindle-display-update.timer
  sudo rm -f /home/admin/kindle-display-server.service /home/admin/kindle-display-update.service /home/admin/kindle-display-update.timer /home/admin/kindle-display.env
}
