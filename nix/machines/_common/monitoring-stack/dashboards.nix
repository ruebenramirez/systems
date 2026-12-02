# Grafana dashboards, generated from the fleet inventory and shipped to the
# cluster as sidecar-discovered ConfigMaps (label `grafana_dashboard: "1"`).
#
# Two dashboards carry the drill-down the status page links into:
#   fleet-host-health    ?var-host=<host>     one host's CPU/RAM/disk/IO/systemd
#   fleet-service-probes ?var-service=<name>  one service's probes and cert age
# One is a per-service drill-down for the inference stack (halogen-inference);
# everything else is fleet-wide. Kubernetes-level dashboards (apiserver, etcd,
# scheduler, pods/nodes) ship with kube-prometheus-stack and are not duplicated
# here.
{ inventory }:
let
  ds = {
    type = "prometheus";
    uid = "prometheus";
  };

  # Panel constructors keep the dashboards below readable.
  ts =
    {
      id,
      title,
      expr,
      legend ? "{{instance}}",
      unit ? "short",
      x,
      y,
      w ? 12,
      h ? 8,
      min ? null,
      max ? null,
      stack ? false,
      instant ? false,
      extraTargets ? [ ],
    }:
    {
      inherit id title;
      type = "timeseries";
      datasource = ds;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      fieldConfig = {
        defaults = {
          inherit unit min max;
          custom = {
            inherit stack;
            fillOpacity = 10;
            lineWidth = 1;
            showPoints = "never";
          };
        };
        overrides = [ ];
      };
      targets = [
        {
          inherit expr instant;
          legendFormat = legend;
          refId = "A";
        }
      ]
      ++ extraTargets;
    };

  stat =
    {
      id,
      title,
      expr,
      unit ? "short",
      x,
      y,
      w ? 4,
      h ? 4,
      threshold ? null,
      reduce ? "last",
      min ? null,
      max ? null,
    }:
    {
      inherit id title;
      type = "stat";
      datasource = ds;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      fieldConfig = {
        defaults = {
          inherit unit min max;
          mappings = [ ];
          thresholds =
            if threshold == null then
              {
                mode = "absolute";
                steps = [ { color = "green"; } ];
              }
            else
              {
                mode = "absolute";
                steps = threshold;
              };
        };
        overrides = [ ];
      };
      options = {
        colorMode = "background";
        graphMode = "none";
        reduceOptions = {
          calcs = [ reduce ];
          fields = "";
          values = false;
        };
        textMode = "auto";
      };
      targets = [
        {
          expr = builtins.replaceStrings [ "$__range_var" ] [ "5m" ] expr;
          instant = true;
          intervalFactor = 1;
          refId = "A";
        }
      ];
    };

  table =
    {
      id,
      title,
      expr,
      x,
      y,
      w ? 24,
      h ? 8,
      instant ? true,
      legend ? "",
    }:
    {
      inherit id title;
      type = "table";
      datasource = ds;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      options = {
        showHeader = true;
        footer = {
          reducer = [ "count" ];
          countRows = false;
          show = false;
        };
        sortBy = [ ];
      };
      fieldConfig = {
        defaults = {
          custom = { };
        };
        overrides = [ ];
      };
      targets = [
        {
          inherit expr instant;
          format = "table";
          refId = "A";
        }
      ];
    };

  row = id: title: y: {
    inherit id title y;
    type = "row";
    collapsed = false;
    gridPos = {
      h = 1;
      w = 24;
      x = 0;
      inherit y;
    };
    panels = [ ];
  };

  queryVar = name: query: label: {
    inherit name label;
    type = "query";
    datasource = ds;
    query = {
      query = builtins.replaceStrings [ "$NAME" ] [ name ] query;
      refId = "${name}-var";
    };
    refresh = 2;
    regex = "";
    sort = 1;
    multi = false;
    includeAll = false;
    options = [ ];
    current = { };
  };

  dashboard =
    {
      uid,
      title,
      tags ? [ ],
      panels,
      varList ? [ ],
      description ? "",
    }:
    {
      inherit uid title;
      annotations = {
        list = [
          {
            builtIn = 1;
            datasource = {
              type = "grafana";
              uid = "-- Grafana --";
            };
            enable = true;
            hide = true;
            iconColor = "rgba(0, 211, 255, 1)";
            name = "Annotations & Alerts";
            type = "dashboard";
          }
        ];
      };
      editable = true;
      fiscalYearStartMonth = 0;
      graphTooltip = 1;
      id = null;
      inherit description;
      links = [ ];
      liveNow = false;
      inherit panels;
      refresh = "1m";
      schemaVersion = 39;
      tags = tags ++ [ "fleet" ];
      templating = {
        list = varList;
      };
      time = {
        from = "6h";
        to = "now";
      };
      timepicker = { };
      timezone = "";
      version = 1;
      weekStart = "";
    };

  fsFilter = ''fstype!~"tmpfs|ramfs|vfat|overlay|autofs"'';

  # ZFS pools from the inventory, as PromQL selectors. See `zfsPools` in
  # nix/lib/inventory.nix for why these read capacity off a dataset mountpoint.
  poolMounts = builtins.concatStringsSep "|" (map (p: p.mountpoint) inventory.zfsPools);
  poolNames = builtins.concatStringsSep "|" (map (p: p.pool) inventory.zfsPools);
  poolAvail = ''node_filesystem_avail_bytes{fstype="zfs",mountpoint=~"${poolMounts}"}'';
  poolSize = ''node_filesystem_size_bytes{fstype="zfs",mountpoint=~"${poolMounts}"}'';

  # Steps for "fraction of the pool still free": the alert thresholds are
  # TankCapacityLow at 15%, so the panel turns amber where the page would fire.
  freeSteps = [
    { color = "red"; }
    {
      color = "orange";
      value = 0.15;
    }
    {
      color = "green";
      value = 0.30;
    }
  ];

  # One row of the overview dashboard, generated per inventoried pool: a full
  # pool needs both how much is left and how fast the rest is going, so each pool
  # gets a percent tile and an absolute tile, then a shared trend and projection.
  # Tile width divides the 24-column grid so adding a pool reflows rather than
  # overflowing it.
  zfsPanels =
    let
      tileW = 24 / (2 * builtins.length inventory.zfsPools);
      # Generated ids start at 100 so a pool count nobody predicted cannot
      # collide with the panels numbered by hand elsewhere in this dashboard.
      poolTiles = i: p: [
        (stat {
          id = 100 + i * 2;
          title = "${p.pool} free";
          unit = "percentunit";
          min = 0;
          max = 1;
          x = i * 2 * tileW;
          y = 38;
          w = tileW;
          threshold = freeSteps;
          expr = ''
            node_filesystem_avail_bytes{host="${p.host}",mountpoint="${p.mountpoint}"}
              / node_filesystem_size_bytes{host="${p.host}",mountpoint="${p.mountpoint}"}
          '';
        })
        (stat {
          id = 101 + i * 2;
          title = "${p.pool} used";
          unit = "bytes";
          x = (i * 2 + 1) * tileW;
          y = 38;
          w = tileW;
          expr = ''node_filesystem_size_bytes{host="${p.host}",mountpoint="${p.mountpoint}"} - node_filesystem_avail_bytes{host="${p.host}",mountpoint="${p.mountpoint}"}'';
        })
      ];
      after = 100 + 2 * builtins.length inventory.zfsPools;
    in
    [
      (row 30 "ZFS storage" 37)
    ]
    ++ builtins.concatLists (
      builtins.genList (i: poolTiles i (builtins.elemAt inventory.zfsPools i)) (
        builtins.length inventory.zfsPools
      )
    )
    ++ [
      (stat {
        # Fleet-wide, not just the inventoried pools: a pool nobody sizes should
        # still be caught when it stops being ONLINE.
        id = after;
        title = "Zpools not online (fleet-wide)";
        x = 16;
        y = 42;
        w = 8;
        threshold = [
          { color = "green"; }
          {
            color = "red";
            value = 1;
          }
        ];
        expr = ''count(node_zfs_zpool_state{state!="online"} == 1) or vector(0)'';
      })
      (ts {
        id = after + 1;
        title = "Pool space free";
        unit = "percentunit";
        min = 0;
        max = 1;
        x = 0;
        y = 42;
        w = 8;
        legend = "{{host}} {{mountpoint}}";
        expr = "${poolAvail} / ${poolSize}";
      })
      (ts {
        id = after + 2;
        title = "Space predicted to remain (4d horizon; negative = full)";
        unit = "bytes";
        x = 8;
        y = 42;
        w = 8;
        legend = "{{host}} {{mountpoint}}";
        expr = "predict_linear(${poolAvail}[24h], 4 * 24 * 3600)";
      })
      (ts {
        id = after + 3;
        title = "Pool dataset throughput";
        unit = "Bps";
        x = 0;
        y = 50;
        w = 24;
        legend = "{{host}} {{dataset}} read";
        expr = ''rate(node_zfs_zpool_dataset_nread{zpool=~"${poolNames}"}[5m])'';
        extraTargets = [
          {
            expr = ''rate(node_zfs_zpool_dataset_nwritten{zpool=~"${poolNames}"}[5m])'';
            legendFormat = "{{host}} {{dataset}} written";
            refId = "B";
          }
        ];
      })
      # Scrub visibility. A scrub saturates every disk it touches, which is why
      # HostDiskIOSaturated is inhibited while PoolScrubRunning fires -- so the
      # thing that explains a quiet saturation alert has to be visible somewhere,
      # or "no pages" and "monitoring is broken" look identical. The progress and
      # countdown series only exist while a scan is running, so these panels are
      # blank on an idle fleet by design.
      (stat {
        id = after + 4;
        title = "Pools scrubbing";
        x = 0;
        y = 58;
        w = 4;
        h = 4;
        threshold = [
          { color = "green"; }
          {
            color = "orange";
            value = 1;
          }
        ];
        expr = "count(zpool_scrub_state == 1) or vector(0)";
      })
      (stat {
        id = after + 5;
        title = "Scrub time remaining";
        unit = "s";
        x = 4;
        y = 58;
        w = 4;
        h = 4;
        expr = "zpool_scrub_seconds_remaining";
      })
      (ts {
        id = after + 6;
        title = "Scrub progress";
        unit = "percent";
        min = 0;
        max = 100;
        x = 8;
        y = 58;
        w = 16;
        h = 4;
        legend = "{{host}} {{pool}}";
        expr = "zpool_scrub_percent_done";
      })
    ];

  hostHealth = dashboard {
    uid = "fleet-host-health";
    title = "Fleet Host Health";
    description = "Per-host drill-down: what one machine is doing right now.";
    varList = [
      (queryVar "host" "label_values(node_uname_info, host)" "Host")
    ];
    panels = [
      (row 1 "Vitals" 0)
      (stat {
        id = 2;
        title = "Scraping";
        x = 0;
        y = 1;
        expr = ''up{job="fleet-node-exporters", host="$host"}'';
        threshold = [
          { color = "red"; }
          { color = "green"; }
        ];
      })
      (stat {
        id = 3;
        title = "Uptime";
        x = 4;
        y = 1;
        unit = "s";
        expr = ''time() - node_boot_time_seconds{host="$host"}'';
      })
      (stat {
        id = 4;
        title = "CPU busy";
        x = 8;
        y = 1;
        unit = "percent";
        threshold = [
          { color = "green"; }
          {
            color = "orange";
            value = 80;
          }
          {
            color = "red";
            value = 95;
          }
        ];
        expr = ''(1 - avg(rate(node_cpu_seconds_total{host="$host",mode="idle"}[5m]))) * 100'';
      })
      (stat {
        id = 5;
        title = "Memory used";
        x = 12;
        y = 1;
        unit = "percent";
        threshold = [
          { color = "green"; }
          {
            color = "orange";
            value = 80;
          }
          {
            color = "red";
            value = 92;
          }
        ];
        expr = ''(1 - node_memory_MemAvailable_bytes{host="$host"} / node_memory_MemTotal_bytes{host="$host"}) * 100'';
      })
      (stat {
        id = 6;
        title = "Load 15";
        x = 16;
        y = 1;
        expr = ''node_load15{host="$host"}'';
      })
      (stat {
        id = 7;
        title = "Failed units";
        x = 20;
        y = 1;
        threshold = [
          { color = "green"; }
          {
            color = "red";
            value = 1;
          }
        ];
        expr = ''count(node_systemd_unit_state{host="$host",state="failed"} == 1) or vector(0)'';
      })
      (row 8 "CPU / memory" 5)
      (ts {
        id = 9;
        title = "CPU by mode";
        unit = "percentunit";
        min = 0;
        max = 1;
        stack = true;
        x = 0;
        y = 6;
        w = 12;
        legend = "{{mode}}";
        expr = ''avg by (mode) (rate(node_cpu_seconds_total{host="$host"}[5m]))'';
      })
      (ts {
        id = 10;
        title = "Memory";
        unit = "bytes";
        x = 12;
        y = 6;
        w = 12;
        legend = "{{state}}";
        expr = ''node_memory_MemTotal_bytes{host="$host"} - node_memory_MemAvailable_bytes{host="$host"}'';
      })
      (ts {
        id = 11;
        title = "CPU load average";
        x = 0;
        y = 14;
        w = 12;
        legend = "{{item}}";
        expr = ''node_load{host="$host"}'';
      })
      (ts {
        id = 12;
        title = "Context switches / interrupts";
        x = 12;
        y = 14;
        w = 12;
        legend = "{{item}}";
        expr = ''rate(node_context_switches_total{host="$host"}[5m]) or rate(node_intr_total{host="$host"}[5m])'';
      })
      (row 13 "Disk" 22)
      (ts {
        id = 14;
        title = "Filesystem used";
        unit = "percentunit";
        min = 0;
        max = 1;
        x = 0;
        y = 23;
        legend = "{{mountpoint}} ({{device}})";
        expr = ''1 - node_filesystem_avail_bytes{host="$host",${fsFilter}} / node_filesystem_size_bytes{host="$host",${fsFilter}}'';
      })
      (ts {
        id = 15;
        title = "Space predicted to remain (4h horizon; negative = full)";
        unit = "bytes";
        x = 12;
        y = 23;
        legend = "{{mountpoint}}";
        expr = ''predict_linear(node_filesystem_avail_bytes{host="$host",${fsFilter}}[6h], 4 * 3600)'';
      })
      (ts {
        id = 16;
        title = "Disk I/O utilisation";
        unit = "percentunit";
        min = 0;
        x = 0;
        y = 31;
        legend = "{{device}}";
        expr = ''rate(node_disk_io_time_seconds_total{host="$host"}[5m])'';
      })
      (ts {
        id = 17;
        title = "Disk throughput";
        unit = "Bps";
        x = 12;
        y = 31;
        legend = "{{device}} {{operation}}";
        expr = ''rate(node_disk_read_bytes_total{host="$host"}[5m]) or rate(node_disk_written_bytes_total{host="$host"}[5m])'';
      })
      (row 18 "Network" 39)
      (ts {
        id = 19;
        title = "Bandwidth";
        unit = "Bps";
        x = 0;
        y = 40;
        legend = "{{device}} {{direction}}";
        expr = ''rate(node_network_receive_bytes_total{host="$host"}[5m]) or rate(node_network_transmit_bytes_total{host="$host"}[5m])'';
      })
      (ts {
        id = 20;
        title = "Interface errors / drops";
        x = 12;
        y = 40;
        legend = "{{device}} {{direction}}";
        expr = ''rate(node_network_receive_errs_total{host="$host"}[5m]) or rate(node_network_transmit_errs_total{host="$host"}[5m]) or rate(node_network_receive_drop_total{host="$host"}[5m])'';
      })
      # Shown for every host: on a box with no GPU the collector writes nothing,
      # so these panels stay empty rather than inventing a series.
      (row 23 "GPU" 48)
      (ts {
        id = 24;
        title = "GPU utilisation";
        unit = "percent";
        min = 0;
        max = 100;
        x = 0;
        y = 49;
        w = 8;
        legend = "{{gpu}}";
        expr = ''gpu_utilization_percent{host="$host"}'';
      })
      (ts {
        id = 25;
        title = "GPU memory used";
        unit = "percentunit";
        min = 0;
        max = 1;
        x = 8;
        y = 49;
        w = 8;
        legend = "{{gpu}}";
        # Fraction of everything the card can address -- VRAM plus the GTT
        # aperture. On a card whose working set is system memory, VRAM alone
        # reads nearly empty while the card is holding gigabytes.
        expr = ''gpu_memory_used_bytes{host="$host"} / gpu_memory_total_bytes{host="$host"}'';
      })
      (ts {
        id = 26;
        title = "GPU power";
        unit = "watt";
        min = 0;
        x = 16;
        y = 49;
        w = 8;
        legend = "{{gpu}}";
        expr = ''gpu_power_watts{host="$host"}'';
      })
      (ts {
        id = 27;
        title = "GPU memory by pool";
        unit = "bytes";
        min = 0;
        x = 0;
        y = 57;
        w = 12;
        legend = "{{gpu}} {{pool}}";
        expr = ''gpu_memory_pool_used_bytes{host="$host"}'';
      })
      (ts {
        id = 28;
        title = "GPU temperature";
        unit = "celsius";
        min = 0;
        x = 12;
        y = 57;
        w = 12;
        legend = "{{gpu}}";
        expr = ''gpu_temperature_celsius{host="$host"}'';
      })
      # Empty on a host whose inventory entry does not set `smart = true`: the
      # collector writes no file there, so the panels stay blank instead of
      # inventing a series, same as the GPU row above.
      (row 30 "Drive health (SMART)" 65)
      (ts {
        id = 31;
        title = "SMART self-reported health (1 = pass)";
        min = 0;
        max = 1;
        x = 0;
        y = 66;
        w = 6;
        h = 7;
        legend = "{{device}}";
        expr = ''smart_status_passed{host="$host"}'';
      })
      (ts {
        id = 32;
        title = "Disk temperature";
        unit = "celsius";
        min = 0;
        x = 6;
        y = 66;
        w = 6;
        h = 7;
        legend = "{{device}}";
        expr = ''smart_temperature_celsius{host="$host"}'';
      })
      (ts {
        id = 33;
        title = "Reallocated sectors";
        min = 0;
        x = 12;
        y = 66;
        w = 6;
        h = 7;
        legend = "{{device}}";
        expr = ''smart_reallocated_sectors{host="$host"}'';
      })
      (ts {
        id = 34;
        title = "Current pending (unreadable) sectors";
        min = 0;
        x = 18;
        y = 66;
        w = 6;
        h = 7;
        legend = "{{device}}";
        expr = ''smart_current_pending_sectors{host="$host"}'';
      })
      (ts {
        id = 35;
        title = "Uncorrectable sectors";
        min = 0;
        x = 0;
        y = 73;
        w = 8;
        h = 7;
        legend = "{{device}} offline";
        expr = ''smart_offline_uncorrectable{host="$host"}'';
        # Three targets rather than an `or` chain: all three metrics carry the
        # same label set, so `A or B or C` keeps only the first non-empty one per
        # disk and a disk failing two ways at once drew a single line.
        extraTargets = [
          {
            expr = ''smart_reported_uncorrectable{host="$host"}'';
            legendFormat = "{{device}} reported";
            refId = "B";
          }
          {
            expr = ''smart_grown_defect_list{host="$host"}'';
            legendFormat = "{{device}} grown defect";
            refId = "C";
          }
        ];
      })
      (ts {
        id = 36;
        title = "Power-on hours";
        x = 8;
        y = 73;
        w = 8;
        h = 7;
        legend = "{{device}}";
        expr = ''smart_power_on_hours{host="$host"}'';
      })
      (table {
        id = 37;
        title = "Disks seen by SMART";
        x = 16;
        y = 73;
        w = 8;
        h = 7;
        expr = ''smart_device_info{host="$host"}'';
      })
      (row 21 "systemd" 81)
      (table {
        id = 22;
        title = "Failed units";
        x = 0;
        y = 82;
        expr = ''node_systemd_unit_state{host="$host",state="failed"} == 1'';
      })
    ];
  };

  serviceProbes = dashboard {
    uid = "fleet-service-probes";
    title = "Fleet Service Probes";
    description = "Blackbox view of every inventoried service, with TLS expiry.";
    varList = [
      (queryVar "service" "label_values(probe_success, service)" "Service")
      (queryVar "host" "label_values(probe_success{service=\"$service\"}, host)" "Host")
    ];
    panels = [
      (stat {
        id = 1;
        title = "Probe result";
        x = 0;
        y = 0;
        threshold = [
          { color = "red"; }
          {
            color = "green";
            value = 1;
          }
        ];
        expr = ''probe_success{service="$service"}'';
      })
      (stat {
        id = 2;
        title = "Response time";
        x = 4;
        y = 0;
        unit = "s";
        expr = ''probe_duration_seconds{service="$service"}'';
      })
      (stat {
        id = 3;
        title = "TLS cert days left";
        x = 8;
        y = 0;
        unit = "d";
        threshold = [
          { color = "red"; }
          {
            color = "orange";
            value = 14;
          }
          {
            color = "green";
            value = 30;
          }
        ];
        expr = ''(probe_ssl_earliest_cert_expiry{service="$service"} - time()) / 86400'';
      })
      (stat {
        id = 4;
        title = "HTTP status";
        x = 12;
        y = 0;
        expr = ''probe_http_status_code{service="$service"}'';
      })
      (ts {
        id = 5;
        title = "Probe success over time (0 = down)";
        x = 0;
        y = 4;
        w = 12;
        min = 0;
        max = 1;
        legend = "{{instance}}";
        expr = ''probe_success{service="$service"}'';
      })
      (ts {
        id = 6;
        title = "Probe duration";
        unit = "s";
        x = 12;
        y = 4;
        w = 12;
        legend = "{{instance}}";
        expr = ''probe_duration_seconds{service="$service"}'';
      })
      (table {
        id = 7;
        title = "Every service, right now";
        x = 0;
        y = 12;
        expr = "probe_success";
      })
      (table {
        id = 8;
        title = "TLS expiry (days)";
        x = 0;
        y = 20;
        expr = "(probe_ssl_earliest_cert_expiry - time()) / 86400";
      })
    ];
  };

  overview = dashboard {
    uid = "fleet-overview";
    title = "Fleet Overview";
    description = "One screen for the whole fleet: what is up, what is filling, what is firing.";
    panels = [
      (stat {
        id = 1;
        title = "Hosts scraping";
        x = 0;
        y = 0;
        expr = ''count(up{job="fleet-node-exporters"} == 1)'';
      })
      (stat {
        id = 2;
        title = "Probes failing";
        x = 4;
        y = 0;
        threshold = [
          { color = "green"; }
          {
            color = "red";
            value = 1;
          }
        ];
        expr = "count(probe_success == 0) or vector(0)";
      })
      (stat {
        id = 3;
        title = "Alerts firing";
        x = 8;
        y = 0;
        threshold = [
          { color = "green"; }
          {
            color = "orange";
            value = 1;
          }
        ];
        expr = ''count(ALERTS{alertstate="firing", alertname!="Watchdog"}) or vector(0)'';
      })
      (stat {
        id = 4;
        title = "Scrape targets up";
        x = 12;
        y = 0;
        unit = "percentunit";
        min = 0;
        max = 1;
        expr = "count(up == 1) / count(up)";
      })
      (ts {
        id = 5;
        title = "CPU busy by host";
        unit = "percent";
        min = 0;
        max = 100;
        x = 0;
        y = 4;
        w = 12;
        legend = "{{host}}";
        expr = ''(1 - avg by (host) (rate(node_cpu_seconds_total{mode="idle"}[5m]))) * 100'';
      })
      (ts {
        id = 6;
        title = "Memory used by host";
        unit = "percent";
        min = 0;
        max = 100;
        x = 12;
        y = 4;
        w = 12;
        legend = "{{host}}";
        expr = "(1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100";
      })
      (ts {
        id = 7;
        title = "Filesystem free (percent)";
        unit = "percent";
        min = 0;
        max = 100;
        x = 0;
        y = 12;
        w = 12;
        legend = "{{host}} {{mountpoint}}";
        expr = "100 * node_filesystem_avail_bytes{${fsFilter}} / node_filesystem_size_bytes{${fsFilter}} < 30";
      })
      (ts {
        id = 8;
        title = "Services failing";
        x = 12;
        y = 12;
        w = 12;
        legend = "{{service}}";
        expr = "probe_success == 0";
      })
      (table {
        id = 9;
        title = "Hosts not scraping";
        x = 0;
        y = 20;
        expr = ''up{job="fleet-node-exporters"} == 0'';
      })
      # Fleet-wide GPU glance: which box is actually computing, and which is
      # quietly holding all its VRAM. Per-card detail is the host dashboard.
      (row 10 "GPU" 28)
      (ts {
        id = 11;
        title = "GPU utilisation";
        unit = "percent";
        min = 0;
        max = 100;
        x = 0;
        y = 29;
        w = 12;
        legend = "{{host}} {{gpu}}";
        expr = "gpu_utilization_percent";
      })
      (ts {
        id = 12;
        title = "GPU memory used";
        unit = "bytes";
        min = 0;
        x = 12;
        y = 29;
        w = 12;
        legend = "{{host}} {{gpu}}";
        expr = "gpu_memory_used_bytes";
      })
    ]
    ++ zfsPanels;
  };

  # Per-service drill-down for the halogen inference stack on fwai0: the
  # engine's own /metrics (requests, tokens, queue, KV pool, prompt cache)
  # beside the GPU, residency and NVMe series the textfile collectors export.
  # Every panel is host-scoped by $host so a second engine inherits it.
  halogenInference = dashboard {
    uid = "halogen-inference";
    title = "Halogen Inference";
    description = "One screen for the inference stack: what the engine served, how the GPU and memory track it, and what the model drive does when residency fails.";
    varList = [
      (queryVar "host" "label_values(up{job=\"inference-engines\"}, host)" "Engine host")
    ];
    panels = [
      (row 50 "Engine" 0)
      (stat {
        id = 1;
        title = "Engine up";
        x = 0;
        y = 1;
        expr = ''up{job="inference-engines", host="$host"}'';
        threshold = [
          { color = "red"; }
          { color = "green"; }
        ];
      })
      (stat {
        id = 2;
        title = "Requests / min";
        x = 4;
        y = 1;
        expr = ''sum(rate(halogen:requests_total{host="$host"}[5m])) * 60'';
      })
      (stat {
        id = 3;
        title = "Decode tok/s";
        x = 8;
        y = 1;
        expr = ''llamacpp:predicted_tokens_seconds{host="$host"}'';
      })
      (stat {
        id = 4;
        title = "GPU util";
        unit = "percent";
        min = 0;
        max = 100;
        x = 12;
        y = 1;
        expr = ''gpu_utilization_percent{host="$host"}'';
      })
      (stat {
        id = 5;
        title = "KV cache used";
        unit = "percentunit";
        min = 0;
        max = 1;
        x = 16;
        y = 1;
        expr = ''llamacpp:kv_cache_usage_ratio{host="$host"}'';
      })
      (stat {
        id = 6;
        title = "Longest queue wait";
        unit = "s";
        x = 20;
        y = 1;
        threshold = [
          { color = "green"; }
          {
            color = "orange";
            value = 30;
          }
          {
            color = "red";
            value = 60;
          }
        ];
        expr = ''halogen:queue_wait_longest_seconds{host="$host"}'';
      })

      (row 51 "Requests" 5)
      (ts {
        id = 7;
        title = "Request rate";
        unit = "reqps";
        x = 0;
        y = 6;
        w = 8;
        legend = "completed";
        expr = ''sum(rate(halogen:requests_total{host="$host"}[5m]))'';
      })
      (ts {
        id = 8;
        title = "In flight / deferred";
        x = 8;
        y = 6;
        w = 8;
        legend = "processing";
        expr = ''llamacpp:requests_processing{host="$host"}'';
        extraTargets = [
          {
            expr = ''llamacpp:requests_deferred{host="$host"}'';
            legendFormat = "deferred";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 9;
        title = "Queue churn";
        x = 16;
        y = 6;
        w = 8;
        legend = "waited for a slot";
        expr = ''rate(halogen:queue_waited_total{host="$host"}[5m])'';
        extraTargets = [
          {
            expr = ''rate(halogen:queue_gave_up_total{host="$host"}[5m])'';
            legendFormat = "gave up waiting";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 10;
        title = "Wait seconds";
        unit = "s";
        x = 0;
        y = 14;
        w = 8;
        legend = "longest wait now";
        expr = ''halogen:queue_wait_longest_seconds{host="$host"}'';
        extraTargets = [
          {
            expr = ''halogen:busy_for_seconds{host="$host"}'';
            legendFormat = "oldest request running";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 11;
        title = "KV pool starved (1 = waiting for room)";
        min = 0;
        max = 1;
        x = 8;
        y = 14;
        w = 8;
        legend = "waiting for room";
        expr = ''halogen:kv_pool_waiting_for_room{host="$host"}'';
      })
      (ts {
        id = 12;
        title = "KV pool (tokens / positions)";
        x = 16;
        y = 14;
        w = 8;
        legend = "held";
        expr = ''llamacpp:kv_cache_tokens{host="$host"}'';
        extraTargets = [
          {
            expr = ''halogen:kv_pool_reserved_tokens{host="$host"}'';
            legendFormat = "reserved";
            refId = "B";
          }
          {
            expr = ''halogen:kv_pool_positions{host="$host"}'';
            legendFormat = "pool size";
            refId = "C";
          }
        ];
      })

      (row 52 "Throughput & latency" 22)
      (ts {
        id = 13;
        title = "Token throughput (counters)";
        x = 0;
        y = 23;
        w = 8;
        legend = "prompt";
        expr = ''rate(llamacpp:prompt_tokens_total{host="$host"}[5m])'';
        extraTargets = [
          {
            expr = ''rate(llamacpp:tokens_predicted_total{host="$host"}[5m])'';
            legendFormat = "generated";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 14;
        title = "Engine-reported rates (since last scrape)";
        x = 8;
        y = 23;
        w = 8;
        legend = "prompt tok/s";
        expr = ''llamacpp:prompt_tokens_seconds{host="$host"}'';
        extraTargets = [
          {
            expr = ''llamacpp:predicted_tokens_seconds{host="$host"}'';
            legendFormat = "generated tok/s";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 15;
        title = "Seconds per token (derived)";
        unit = "s";
        x = 16;
        y = 23;
        w = 8;
        legend = "prefill";
        expr = ''rate(llamacpp:prompt_seconds_total{host="$host"}[5m]) / rate(llamacpp:prompt_tokens_total{host="$host"}[5m])'';
        extraTargets = [
          {
            expr = ''rate(llamacpp:tokens_predicted_seconds_total{host="$host"}[5m]) / rate(llamacpp:tokens_predicted_total{host="$host"}[5m])'';
            legendFormat = "decode";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 16;
        title = "Draft acceptance";
        unit = "percentunit";
        min = 0;
        max = 1;
        x = 0;
        y = 31;
        w = 8;
        legend = "accepted";
        expr = ''rate(halogen:draft_tokens_accepted_total{host="$host"}[5m]) / rate(halogen:draft_tokens_total{host="$host"}[5m])'';
      })
      (ts {
        id = 17;
        title = "Prompt cache hit rate";
        unit = "percentunit";
        min = 0;
        max = 1;
        x = 8;
        y = 31;
        w = 8;
        legend = "hit rate";
        expr = ''rate(halogen:cache_hits_total{host="$host"}[5m]) / (rate(halogen:cache_hits_total{host="$host"}[5m]) + rate(halogen:cache_misses_total{host="$host"}[5m]))'';
      })
      (ts {
        id = 18;
        title = "Prompt cache size";
        unit = "bytes";
        x = 16;
        y = 31;
        w = 8;
        legend = "memory tier";
        expr = ''halogen:cache_bytes{host="$host"}'';
        extraTargets = [
          {
            expr = ''halogen:cache_disk_bytes{host="$host"}'';
            legendFormat = "disk tier";
            refId = "B";
          }
        ];
      })

      (row 53 "GPU" 39)
      (ts {
        id = 19;
        title = "GPU utilisation";
        unit = "percent";
        min = 0;
        max = 100;
        x = 0;
        y = 40;
        w = 8;
        legend = "{{gpu}}";
        expr = ''gpu_utilization_percent{host="$host"}'';
      })
      (ts {
        id = 20;
        title = "GPU memory by pool";
        unit = "bytes";
        min = 0;
        x = 8;
        y = 40;
        w = 8;
        legend = "{{pool}}";
        expr = ''gpu_memory_pool_used_bytes{host="$host"}'';
      })
      (ts {
        id = 21;
        title = "GPU memory used (VRAM + GTT)";
        unit = "percentunit";
        min = 0;
        max = 1;
        x = 16;
        y = 40;
        w = 8;
        legend = "{{gpu}}";
        expr = ''gpu_memory_used_bytes{host="$host"} / gpu_memory_total_bytes{host="$host"}'';
      })
      (ts {
        id = 22;
        title = "GPU power";
        unit = "watt";
        min = 0;
        x = 0;
        y = 48;
        w = 8;
        legend = "{{gpu}}";
        expr = ''gpu_power_watts{host="$host"}'';
      })
      (ts {
        id = 23;
        title = "GPU temperature";
        unit = "celsius";
        min = 0;
        x = 8;
        y = 48;
        w = 8;
        legend = "{{gpu}}";
        expr = ''gpu_temperature_celsius{host="$host"}'';
      })
      (ts {
        id = 24;
        title = "GPU queue eviction stalls (15m)";
        unit = "s";
        min = 0;
        x = 16;
        y = 48;
        w = 8;
        legend = "evicted seconds";
        expr = ''increase(halogen:gpu_queues_evicted_seconds_total{host="$host"}[15m])'';
      })

      (row 54 "System memory & model residency" 56)
      (ts {
        id = 25;
        title = "System memory";
        unit = "bytes";
        x = 0;
        y = 57;
        w = 8;
        legend = "used";
        expr = ''node_memory_MemTotal_bytes{host="$host"} - node_memory_MemAvailable_bytes{host="$host"}'';
        extraTargets = [
          {
            expr = ''node_memory_MemAvailable_bytes{host="$host"}'';
            legendFormat = "available";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 26;
        title = "Engine memory";
        unit = "bytes";
        x = 8;
        y = 57;
        w = 8;
        legend = "RSS";
        expr = ''halogen_rss_bytes{host="$host"}'';
        extraTargets = [
          {
            expr = ''halogen_mlocked_bytes{host="$host"}'';
            legendFormat = "mlocked";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 27;
        title = "Checkpoint residency (gap = eviction)";
        unit = "bytes";
        x = 16;
        y = 57;
        w = 8;
        legend = "mapped";
        expr = ''halogen_weights_mapped_bytes{host="$host"}'';
        extraTargets = [
          {
            expr = ''halogen_weights_resident_bytes{host="$host"}'';
            legendFormat = "resident";
            refId = "B";
          }
          {
            expr = ''halogen_weights_mapped_bytes{host="$host"} - halogen_weights_resident_bytes{host="$host"}'';
            legendFormat = "evicted gap";
            refId = "C";
          }
        ];
      })
      (ts {
        id = 28;
        title = "Major faults (model off the drive)";
        x = 0;
        y = 65;
        w = 8;
        legend = "major faults/s";
        expr = ''rate(halogen_major_faults_total{host="$host"}[5m])'';
      })
      (ts {
        id = 29;
        title = "Lookup-table worst read (absence = healthy)";
        unit = "s";
        x = 8;
        y = 65;
        w = 8;
        legend = "worst read";
        expr = ''halogen_table_lookup_seconds{host="$host"}'';
      })
      (ts {
        id = 30;
        title = "NVMe read throughput";
        unit = "Bps";
        x = 16;
        y = 65;
        w = 8;
        legend = "read";
        expr = ''rate(nvme_data_units_read_bytes{host="$host"}[15m])'';
      })
      (ts {
        id = 31;
        title = "NVMe endurance";
        unit = "percent";
        min = 0;
        x = 0;
        y = 73;
        w = 8;
        legend = "percentage used";
        expr = ''nvme_percentage_used{host="$host"}'';
        extraTargets = [
          {
            expr = ''nvme_available_spare_percent{host="$host"}'';
            legendFormat = "available spare";
            refId = "B";
          }
        ];
      })
      (ts {
        id = 32;
        title = "NVMe temperature";
        unit = "celsius";
        min = 0;
        x = 8;
        y = 73;
        w = 8;
        legend = "{{device}}";
        expr = ''nvme_temperature_celsius{host="$host"}'';
      })
      (ts {
        id = 33;
        title = "NVMe errors";
        x = 16;
        y = 73;
        w = 8;
        legend = "media errors";
        expr = ''nvme_media_errors_total{host="$host"}'';
        extraTargets = [
          {
            expr = ''nvme_unsafe_shutdowns_total{host="$host"}'';
            legendFormat = "unsafe shutdowns";
            refId = "B";
          }
        ];
      })
    ];
  };

  # One ConfigMap per dashboard, in the shape the grafana sidecar discovers.
  toConfigMap = dash: {
    apiVersion = "v1";
    kind = "ConfigMap";
    metadata = {
      name = "grafana-dash-${dash.uid}";
      namespace = "monitoring";
      labels = {
        grafana_dashboard = "1";
        "app.kubernetes.io/part-of" = "fleet-monitoring";
      };
    };
    data = {
      "${dash.uid}.json" = builtins.toJSON dash;
    };
  };
in
map toConfigMap [
  hostHealth
  serviceProbes
  overview
  halogenInference
]
