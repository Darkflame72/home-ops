# CNPG chart

Installs one CloudNativePG cluster and its standard per-database resources: Barman
`ObjectStore`, daily `ScheduledBackup`, and `PodMonitor`. The chart intentionally
leaves application-specific network policies, database roles/secrets, and cluster
specification in the owning app.

Example Argo CD source (alongside the app's existing Git source):

```yaml
- repoURL: https://github.com/Darkflame72/home-ops.git
  path: charts/cnpg
  targetRevision: main
  helm:
    releaseName: nextcloud-postgres
    valueFiles:
      - $repo/apps/default/nextcloud/cnpg-values.yaml
```

Example `cnpg-values.yaml`:

```yaml
cluster:
  name: nextcloud-postgres
  spec:
    storage:
      size: 20Gi
```

The chart defaults to PostgreSQL 18.6, three instances, 20Gi `openebs-hostpath`
storage, required pod anti-affinity across hostnames, the Barman Cloud plugin,
the `otel_monitor` role, OTel-required `pg_stat_statements` parameters, shared
backup/monitoring settings, and 75m CPU / 256Mi memory requests.
Per-app values only need to specify the cluster name and any cluster-specific
overrides. The S3 destination defaults to `s3://cnpg/<cluster-name>`; set
`backup.destinationPath` only when a different destination is needed.
`cluster.spec` is passed through for those overrides, while the chart enforces
exactly three instances. The Helm release namespace is applied to all
resources. Backups and monitoring are always included. The configured secret must
provide `ACCESS_KEY_ID`, `ACCESS_SECRET_KEY`, and `REGION`.
