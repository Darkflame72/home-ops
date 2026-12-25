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
    instances: 3
    imageName: ghcr.io/cloudnative-pg/postgresql:18.6
    storage:
      size: 20Gi
      storageClass: openebs-hostpath
    plugins:
      - name: barman-cloud.cloudnative-pg.io
        isWALArchiver: true
        parameters:
          barmanObjectName: nextcloud-postgres
backup:
  destinationPath: s3://cnpg/nextcloud-postgres
```

`cluster.spec` is passed through verbatim to CNPG, so app-specific settings and
future CNPG fields remain available. The Helm release namespace is applied to all
resources. Backups and monitoring are always included. The configured secret must
provide `ACCESS_KEY_ID`, `ACCESS_SECRET_KEY`, and `REGION`.
