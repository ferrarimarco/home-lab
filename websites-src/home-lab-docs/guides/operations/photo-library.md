# Photo library

This guide describes how to operate the photo library of the
[Photo Library specification](../../architecture/photo-library.md), which
describes the export checks and their order. The commands run as root on pve2,
reached as the [Linux administration notes](./linux-administration.md) describe.

## Run the export checks

Run the script as the owner of the staging and records datasets. They belong to
a numeric user and group that have no account on pve2, and the script refuses a
records directory that belongs to another user, so `setpriv` gives it that
identity. The usage text describes the checks, the options, the record, and the
exit statuses:

```shell
setpriv --reuid=1000 --regid=100 --clear-groups --no-new-privs photo-export-check --help
```
