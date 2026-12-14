#!/bin/bash

# https://github.com/dennisreimann/kindle-display

USERNAME=kindledisplay
SERVER_PORT=3030
APP_DATA_DIR=/mnt/hdd/app-data/kindle-display
HOME_DIR=/home/$USERNAME
CONFIG_FILE=$APP_DATA_DIR/.env
APP_ROOT_DIR=$HOME_DIR/kindle-display
APP_SERVER_DIR=$APP_ROOT_DIR/server
CRON_FILE=$APP_SERVER_DIR/cron.sh
APP_VERSION=1.4.0

# pinned checksum of the released tarball; update together with APP_VERSION
SHA256=8e6f22f6a8728172703502cd7b1b078c4ae388c9b222347167467dbb02da4647

# command info
if [ $# -eq 0 ] || [ "$1" = "-h" ] || [ "$1" = "-help" ]; then
 echo "small config script to switch kindle-display on or off"
 echo "bonus.kindle-display.sh [on|off]"
 echo "bonus.kindle-display.sh [update]"
 exit 1
fi

# checks the downloaded tarball was not manipulated (checksum test)
verifyKindleTarball() {
  local tarball="$1"
  [ "$(sha256sum "$tarball" | cut -d " " -f1)" = "${SHA256}" ]
}

source /home/admin/raspiblitz.info
source <(/home/admin/_cache.sh get state)

# detects and returns the local mempool instance URL
# (empty when there is no local instance running)
mempoolBaseURL() {
  local localIP localMempoolURL mempoolActive
  localMempoolURL=""
  source /mnt/hdd/app-data/raspiblitz.conf 2>/dev/null
  if [ "${mempoolExplorer}" = "on" ]; then
    mempoolActive=$(sudo systemctl is-active mempool 2>/dev/null)
    if [ "${mempoolActive}" = "active" ]; then
      localIP=$(hostname -I | awk '{print $1}')
      if [ -n "${localIP}" ]; then
        localMempoolURL="http://${localIP}:4080"
      fi
    fi
  fi
  echo "${localMempoolURL}"
}

# detects the local Tor SOCKS address for external API calls
# (empty when the Tor service is not running)
torSocksProxy() {
  if [ "$(sudo systemctl is-active tor 2>/dev/null)" = "active" ]; then
    echo "127.0.0.1:9050"
  fi
}

# renders the kindle-display env file
# usage: kindleDisplayEnv <DISPLAY_RATE1> <DISPLAY_RATE2> <DISPLAY_THEME>
# Tor settings: an existing DISPLAY_SOCKS_PROXY is kept as-is; a legacy
# DISPLAY_FORCE_TOR=true (written by <=0.5.x) gains the local Tor SOCKS
# address when Tor is running and keeps failing closed when it is not.
# Fresh installs use Tor when available (and require it), otherwise direct.
kindleDisplayEnv() {
  local mempoolLine mempoolURL socksLine
  local oldProxy oldForce torAddr socksProxy forceTor
  mempoolURL=$(mempoolBaseURL)
  if [ -n "${mempoolURL}" ]; then
    mempoolLine="MEMPOOL_BASE_URL=\"${mempoolURL}\""
  else
    mempoolLine="# MEMPOOL_BASE_URL=\"https://mempool.space\""
  fi
  oldProxy=$(grep -m1 '^DISPLAY_SOCKS_PROXY=' $CONFIG_FILE 2>/dev/null | cut -d'"' -f2)
  oldForce=$(grep -m1 '^DISPLAY_FORCE_TOR=' $CONFIG_FILE 2>/dev/null | cut -d= -f2)
  torAddr=$(torSocksProxy)
  if [ -n "${oldProxy}" ]; then
    socksProxy="${oldProxy}"
  elif [ -f "$CONFIG_FILE" ]; then
    # upgrade: legacy Tor requirement keeps using the local Tor SOCKS proxy
    if [ "${oldForce}" = "true" ] && [ -n "${torAddr}" ]; then
      socksProxy="${torAddr}"
    fi
  else
    # fresh install: use Tor when it is available
    socksProxy="${torAddr}"
  fi
  if [ -n "${oldForce}" ]; then
    forceTor="${oldForce}"
  elif [ -f "$CONFIG_FILE" ]; then
    forceTor="false"
  elif [ -n "${torAddr}" ]; then
    forceTor="true"
  else
    forceTor="false"
  fi
  if [ -n "${socksProxy}" ]; then
    socksLine="DISPLAY_SOCKS_PROXY=\"${socksProxy}\""
  else
    socksLine="# DISPLAY_SOCKS_PROXY=\"127.0.0.1:9050\""
  fi
  cat <<EOF
# Server port
DISPLAY_SERVER_PORT=$SERVER_PORT

# SOCKS5 proxy (e.g. Tor) for external API calls (host:port).
# Local services (local Mempool) are always reached directly.
${socksLine}

# When true, data updates fail instead of connecting directly when the
# proxy above is not set.
DISPLAY_FORCE_TOR=${forceTor}

# Local Mempool instance to use for data fetching.
# When unset, the public mempool.space is used.
${mempoolLine}

# Exchange rates to show.
# Supported currencies: USD, EUR, GBP, CHF, CAD, AUD, JPY
DISPLAY_RATE1="$1"
DISPLAY_RATE2="$2"

# Display settings: plain (default), onchain, lightning, mining, random
DISPLAY_THEME="$3"
EOF
}

# removes kindle-display service units on setup failure
cleanupKindleDisplayServices() {
  sudo systemctl stop kindle-display-server.service 2>/dev/null
  sudo systemctl stop kindle-display-update.timer 2>/dev/null
  sudo systemctl disable kindle-display-server.service 2>/dev/null
  sudo systemctl disable kindle-display-update.timer 2>/dev/null
  sudo rm -f /etc/systemd/system/kindle-display-server.service
  sudo rm -f /etc/systemd/system/kindle-display-update.service
  sudo rm -f /etc/systemd/system/kindle-display-update.timer
  sudo systemctl daemon-reload
  /home/admin/config.scripts/blitz.conf.sh set kindleDisplay "off" 2>/dev/null
}

# renders the kindle-display systemd unit files
# usage: installKindleDisplayServices
installKindleDisplayServices() {
  cat > /home/admin/kindle-display-server.service <<EOF
[Unit]
Description=Kindle Display Server
Wants=${network}d.service
After=${network}d.service

[Service]
WorkingDirectory=${APP_SERVER_DIR}
ExecStart=/usr/bin/npm start
User=$USERNAME

# Restart on failure but no more than 2 time every 10 minutes (600 seconds). Otherwise stop
Restart=on-failure
StartLimitIntervalSec=600
StartLimitBurst=2

# Hardening measures
PrivateTmp=true
ProtectSystem=full
NoNewPrivileges=true
PrivateDevices=true

[Install]
WantedBy=multi-user.target
EOF
  cat > /home/admin/kindle-display-update.service <<EOF
[Unit]
Description=Kindle Display Update
After=kindle-display-server.service
Requires=kindle-display-server.service

[Service]
Type=oneshot
WorkingDirectory=${APP_SERVER_DIR}
User=$USERNAME
ExecStart=${CRON_FILE}
EOF
  cat > /home/admin/kindle-display-update.timer <<EOF
[Unit]
Description=Kindle Display Update Timer

[Timer]
OnCalendar=*:0/2
Persistent=true

[Install]
WantedBy=timers.target
EOF
  sudo mv /home/admin/kindle-display-server.service /etc/systemd/system/kindle-display-server.service
  sudo mv /home/admin/kindle-display-update.service /etc/systemd/system/kindle-display-update.service
  sudo mv /home/admin/kindle-display-update.timer /etc/systemd/system/kindle-display-update.timer
  sudo systemctl daemon-reload
}

# rolls a failed update back to the pre-update state: restores the previous
# app directory and config file, removes the units this update installed
# when the origin was a legacy 0.5.x setup (they would fight the legacy
# service for the port), and brings either the legacy service/cron entry or
# the prior 1.x units back up
# usage: rollbackKindleDisplay <legacy 0|1>
rollbackKindleDisplay() {
  local legacy="$1"
  if [ "$legacy" = "1" ]; then
    sudo systemctl stop kindle-display-server.service kindle-display-update.timer 2>/dev/null
    sudo systemctl disable kindle-display-server.service kindle-display-update.timer 2>/dev/null
    sudo rm -f /etc/systemd/system/kindle-display-server.service /etc/systemd/system/kindle-display-update.service /etc/systemd/system/kindle-display-update.timer
    sudo systemctl daemon-reload
  fi
  if [ -d "$HOME_DIR/kindle-display-backup" ]; then
    sudo rm -rf $HOME_DIR/kindle-display
    sudo mv $HOME_DIR/kindle-display-backup $HOME_DIR/kindle-display
  fi
  if [ -f "${CONFIG_FILE}.backup" ]; then
    sudo mv ${CONFIG_FILE}.backup $CONFIG_FILE
    sudo chown $USERNAME:$USERNAME $CONFIG_FILE
    sudo -u $USERNAME ln -sfn $CONFIG_FILE $APP_SERVER_DIR/.env
  fi
  if [ "$legacy" = "1" ]; then
    # bring the legacy service and cron entry back
    if [ -f /etc/cron.d/kindle-display.migrated ]; then
      sudo mv /etc/cron.d/kindle-display.migrated /etc/cron.d/kindle-display
    fi
    sudo systemctl start kindle-display.service 2>/dev/null
  else
    # 1.x origin: the units were replaced in place - start them again
    sudo systemctl start kindle-display-server.service 2>/dev/null
    sudo systemctl start kindle-display-update.timer 2>/dev/null
  fi
}

# polls whether the kindle-display server service is failing after start
# (unit uses Restart=on-failure with a burst limit of 2 restarts in 600s)
# usage: systemdPollServerHealth (returns 0 only when the unit is active;
# returns 1 when it failed or never became active during the window)
systemdPollServerHealth() {
  local i
  for i in $(seq 1 10); do
    if [ "$(sudo systemctl is-failed kindle-display-server.service 2>/dev/null)" = "failed" ]; then
      return 1
    fi
    if [ "$(sudo systemctl is-active kindle-display-server.service 2>/dev/null)" = "active" ]; then
      return 0
    fi
    sleep 2
  done
  return 1
}

# switch on
if [ "$1" = "1" ] || [ "$1" = "on" ]; then
  echo "*** INSTALL KINDLE-DISPLAY ***"

  isInstalled=$(sudo ls $HOME_DIR 2>/dev/null | grep -c 'kindle-display')
  if [ ${isInstalled} -eq 0 ]; then
    # install dependencies
    sudo apt update
    sudo apt install -y firefox-esr pngcrush

    # install nodeJS
    /home/admin/config.scripts/bonus.nodejs.sh on

    # add user
    sudo adduser --system --group --home /home/$USERNAME $USERNAME

    # install kindle-display
    echo "# install .."
    cd $HOME_DIR
    sudo -u $USERNAME wget https://github.com/dennisreimann/kindle-display/archive/v$APP_VERSION.tar.gz
    if ! verifyKindleTarball "v$APP_VERSION.tar.gz"; then
      echo "# FAIL # Downloaded kindle-display tarball not matching SHA256 checksum: ${SHA256}"
      exit 1
    fi
    sudo -u $USERNAME tar -xzf v$APP_VERSION.tar.gz kindle-display-$APP_VERSION/server
    sudo -u $USERNAME mv kindle-display{-$APP_VERSION,}
    sudo -u $USERNAME rm v$APP_VERSION.tar.gz
    cd kindle-display/server
    sudo -u $USERNAME npm install
    if ! [ $? -eq 0 ]; then
        echo "FAIL - npm install did not run correctly, aborting"
        exit 1
    fi

    # setup kindle-display config
    sudo mkdir -p $APP_DATA_DIR
    sudo chown $USERNAME:$USERNAME $APP_DATA_DIR

    echo "# create config file"
    if [[ ! -f "$CONFIG_FILE" ]]; then
      configFile=/home/admin/kindle-display.env
      touch $configFile
      sudo chmod 600 $configFile || exit 1
      kindleDisplayEnv "USD" "EUR" "random" > $configFile
      sudo mv $configFile $CONFIG_FILE
    fi

    sudo chown $USERNAME:$USERNAME $CONFIG_FILE

    # link config to app
    sudo -u $USERNAME ln -s $CONFIG_FILE $APP_SERVER_DIR/.env

    # open firewall
    echo "# firewall kindle-display service"
    sudo ufw allow $SERVER_PORT comment 'kindle-display HTTP'

    # install services
    echo "# prepare kindle-display services"
    installKindleDisplayServices

    echo "# enable kindle-display services"
    if ! sudo systemctl enable kindle-display-server.service || ! sudo systemctl enable kindle-display-update.timer; then
      echo "# FAIL # kindle-display service enable failed"
      cleanupKindleDisplayServices
      exit 1
    fi

    # https://github.com/raspiblitz/raspiblitz/issues/1375
    if [ "${state}" == "ready" ]; then
      echo "# starting kindle-display service"
      sudo systemctl start kindle-display-server.service || { echo "# FAIL # kindle-display server failed to start"; cleanupKindleDisplayServices; exit 1; }
      sudo systemctl start kindle-display-update.timer || { echo "# FAIL # kindle-display timer failed to start"; cleanupKindleDisplayServices; exit 1; }
      if ! systemdPollServerHealth || [ "$(sudo systemctl is-active kindle-display-update.timer 2>/dev/null)" != "active" ]; then
        echo "# FAIL # kindle-display service failed to start"
        cleanupKindleDisplayServices
        exit 1
      fi
    fi

    echo "OK - the KINDLE-DISPLAY script is now installed."
    echo ""
    echo "Switch to the '$USERNAME' user and adapt the settings in $CONFIG_FILE"

    # setting value in raspi blitz config
    /home/admin/config.scripts/blitz.conf.sh set kindleDisplay "on"
  else
    echo "KINDLE-DISPLAY already installed."
  fi

  exit 0
fi

# update
if [ "$1" = "update" ]; then
  isInstalled=$(sudo ls $HOME_DIR 2>/dev/null | grep -c kindle-display)
  if [ ${isInstalled} -gt 0 ]; then
    echo "*** UPDATE KINDLE-DISPLAY ***"
    cd $HOME_DIR || exit 1

    current=$(node -p "require('./kindle-display/server/package.json').version")
    if [ "$current" = "$APP_VERSION" ]; then
      echo "*** KINDLE-DISPLAY IS ALREADY UPDATED TO $APP_VERSION ***"
      exit 0
    fi

    # a legacy 0.5.x installation carries kindle-display.service and/or the
    # cron entry; remember it so failures can roll back to it
    legacyUpdate=""
    if [ -f /etc/systemd/system/kindle-display.service ] || [ -f /etc/cron.d/kindle-display ]; then
      legacyUpdate=1
    fi

    # neutralize the legacy 0.5.x setup (single service + cron entry), if
    # present: stop the service, park the cron file so it cannot fire
    # mid-update; both are retired for good only after the new units verify
    sudo systemctl stop kindle-display.service 2>/dev/null
    if [ -f /etc/cron.d/kindle-display ]; then
      sudo mv /etc/cron.d/kindle-display /etc/cron.d/kindle-display.migrated
    fi

    sudo systemctl stop kindle-display-server.service
    sudo systemctl stop kindle-display-update.timer
    sudo -u $USERNAME wget https://github.com/dennisreimann/kindle-display/archive/v$APP_VERSION.tar.gz
    if ! verifyKindleTarball "v$APP_VERSION.tar.gz"; then
      echo "# FAIL # Downloaded kindle-display tarball not matching SHA256 checksum: ${SHA256}"
      rollbackKindleDisplay "$legacyUpdate"
      exit 1
    fi
    sudo -u $USERNAME tar -xzf v$APP_VERSION.tar.gz kindle-display-$APP_VERSION/server
    sudo -u $USERNAME mv kindle-display{,-backup}
    sudo -u $USERNAME mv kindle-display{-$APP_VERSION,}
    sudo -u $USERNAME rm v$APP_VERSION.tar.gz
    cd kindle-display/server
    sudo -u $USERNAME npm install
    if ! [ $? -eq 0 ]; then
        echo "FAIL - npm install did not run correctly, aborting"
        rollbackKindleDisplay "$legacyUpdate"
        exit 1
    fi

    # migrate config file
    echo "# migrate config file"
    rate1=$(grep -m1 '^DISPLAY_RATE1=' $CONFIG_FILE 2>/dev/null | cut -d'"' -f2)
    rate1=${rate1:-USD}
    rate2=$(grep -m1 '^DISPLAY_RATE2=' $CONFIG_FILE 2>/dev/null | cut -d'"' -f2)
    rate2=${rate2:-EUR}
    theme=$(grep -m1 '^DISPLAY_THEME=' $CONFIG_FILE 2>/dev/null | cut -d'"' -f2)
    theme=${theme:-random}
    sudo -u $USERNAME cp $CONFIG_FILE ${CONFIG_FILE}.backup 2>/dev/null
    configFile=/home/admin/kindle-display.env
    touch $configFile
    sudo chmod 600 $configFile || { rollbackKindleDisplay "$legacyUpdate"; exit 1; }
    kindleDisplayEnv "$rate1" "$rate2" "$theme" > $configFile
    sudo mv $configFile $CONFIG_FILE
    sudo chown $USERNAME:$USERNAME $CONFIG_FILE

    # link config to app
    sudo -u $USERNAME ln -s $CONFIG_FILE $APP_SERVER_DIR/.env
    cd -

    # install and enable the new service units before anything else runs on
    # them: a 0.5.x installation has none, it used kindle-display.service
    # plus /etc/cron.d/kindle-display
    echo "# prepare kindle-display services"
    installKindleDisplayServices
    echo "# enable kindle-display services"
    if ! sudo systemctl enable kindle-display-server.service || ! sudo systemctl enable kindle-display-update.timer; then
      echo "# FAIL # kindle-display service enable failed"
      rollbackKindleDisplay "$legacyUpdate"
      exit 1
    fi

    sudo systemctl start kindle-display-server.service || { echo "# FAIL # kindle-display server failed to start"; rollbackKindleDisplay "$legacyUpdate"; exit 1; }
    sudo systemctl start kindle-display-update.timer || { echo "# FAIL # kindle-display timer failed to start"; rollbackKindleDisplay "$legacyUpdate"; exit 1; }
    if ! systemdPollServerHealth || [ "$(sudo systemctl is-active kindle-display-update.timer 2>/dev/null)" != "active" ]; then
      echo "# FAIL # kindle-display service failed to start"
      rollbackKindleDisplay "$legacyUpdate"
      exit 1
    fi

    # the new units are installed, enabled and verified: retire the legacy
    # 0.5.x setup for good, then drop the rollback copy
    sudo systemctl disable kindle-display.service 2>/dev/null
    sudo rm -f /etc/systemd/system/kindle-display.service
    sudo rm -f /etc/cron.d/kindle-display.migrated
    sudo systemctl daemon-reload
    sudo -u $USERNAME rm -rf kindle-display-backup

    echo "*** KINDLE-DISPLAY UPDATED to $APP_VERSION ***"
  else
    echo "*** KINDLE-DISPLAY IS NOT INSTALLED ***"
  fi

  exit 0
fi

# switch off
if [ "$1" = "0" ] || [ "$1" = "off" ]; then
  echo "*** UNINSTALL KINDLE-DISPLAY ***"
  isInstalled=$(sudo ls $HOME_DIR 2>/dev/null | grep -c 'kindle-display')

  if [ ${isInstalled} -eq 1 ]; then
    echo "*** REMOVING KINDLE-DISPLAY ***"

    # setting value in raspi blitz config
    /home/admin/config.scripts/blitz.conf.sh set kindleDisplay "off"

    # uninstall service
    sudo systemctl stop kindle-display-server.service
    sudo systemctl stop kindle-display-update.timer
    sudo systemctl disable kindle-display-server.service
    sudo systemctl disable kindle-display-update.timer
    sudo rm /etc/systemd/system/kindle-display-server.service
    sudo rm /etc/systemd/system/kindle-display-update.service
    sudo rm /etc/systemd/system/kindle-display-update.timer

    # close port on firewall
    sudo ufw deny $SERVER_PORT

    # remove config
    sudo rm -rf $APP_DATA_DIR

    # delete user and home directory
    sudo userdel -rf $USERNAME

    echo "OK KINDLE-DISPLAY removed."
  else
    echo "KINDLE-DISPLAY is not installed."
  fi

  exit 0
fi

echo "FAIL - Unknown Parameter $1"
exit 1
