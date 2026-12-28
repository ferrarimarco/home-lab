# Design Spec: Photo Library

## Implementation Status

| Component / Feature                             | Status                    | Details                                                                                                                                                                                                                                                                                                                                                    |
| :---------------------------------------------- | :------------------------ | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Staging and records datasets, staging share** | **Fully Implemented**     | Both datasets exist on pve2, readable by their owner alone; nas-pve2 binds the staging one and exports it as `photos-import`. Not yet mounted from a client.                                                                                                                                                                                               |
| **Photo guest (`photos-pve2`)**                 | **Fully Implemented**     | The `photos` role, the host, its container, its dataset, and its state directory ([Placement](#placement)).                                                                                                                                                                                                                                                |
| **Database dump**                               | **Fully Implemented**     | Immich's own dump job, which runs with the database role the NixOS module creates ([Storage](#storage)); the guest has written no dump on the schedule yet.                                                                                                                                                                                                |
| **Library backup job**                          | **Fully Implemented**     | The `restic-backup-photos` job that the [Backups specification](./backups.md) defines.                                                                                                                                                                                                                                                                     |
| **Probe export**                                | **Missing**               | A small album, exported before the first schedule is set up ([assumptions](#assumptions-the-rollout-verifies)).                                                                                                                                                                                                                                            |
| **Google Photos exports**                       | **Missing**               | One schedule per account, whose archives arrive through the pull of the [Google Account Backup](./google-account-backup.md); none set up yet. The archive checks run on the pve2 node as UID 1000, which has no account there: this step chooses between an account created through Ansible and the numeric UID.                                           |
| **Imports and export checks**                   | **Partially Implemented** | The files of the other machine included ([Exports and imports](#exports-and-imports)). The node role installs the script of checks 1 and 2 and of the sample of check 4 ([Export checks](#export-checks)), not yet applied on pve2; checks 3 and 5 and the imports are missing. Nothing records yet what a person decides on a `review` result of check 2. |
| **Restore rehearsal**                           | **Missing**               |                                                                                                                                                                                                                                                                                                                                                            |
| **Phone backup**                                | **Missing**               |                                                                                                                                                                                                                                                                                                                                                            |
| **Later archives and metadata step**            | **Missing**               | The step that writes the edits made in Google Photos to assets that the library already holds; no code yet.                                                                                                                                                                                                                                                |
| **Deletion check**                              | **Missing**               |                                                                                                                                                                                                                                                                                                                                                            |
| **Monitoring**                                  | **Fully Implemented**     | The probe and the scrape are declared with the guest, and the dump age warning with the backup job ([Monitoring](#monitoring)).                                                                                                                                                                                                                            |
| **Offsite copy**                                | **Missing**               | Done by the second copy of the restic repositories, a [Backup](./README.md#backup) todo item that waits on a destination.                                                                                                                                                                                                                                  |

## Goal

Make the lab the complete repository of the household's photos and videos: an
[Immich](https://github.com/immich-app/immich) server that the phones back up
to, with a second copy on another disk and a third outside the home, and bring
in what exists today with checks that bound what can be lost on the way.

## Scope

What goes into the library, where the server runs and why, how the existing
photos are exported and checked, how a deletion in Google Photos is checked, how
the phones back up, where the copies are, and what is monitored. The procedures
(the export request, the import commands, the phone setup) belong in an
operations guide written with the rollout.

How a Takeout archive travels from Google to pve2, and what the Google accounts
hold besides the photos, are the subject of the
[Google Account Backup](./google-account-backup.md) specification. This design
starts where an archive is on the staging dataset.

Account names, people's names, and directory names that carry them stay out of
the repository.

## What goes into the library

- The Google Photos libraries of the household's Google accounts: about 200 GB
  in total, backed up at original quality (stated on 2026-11-23).
- About 100 GB of files on a machine outside the lab, which are not in Google
  Photos.
- From then on, what the Android phones capture.

The library is the complete repository, and Google Photos becomes a convenience
copy (decided on 2026-11-27): the phones keep uploading to it, and it may hold
less than the library, because items are deleted there to stay within the
storage quota. Three rules govern those deletions:

- An item is deleted from Google Photos only once the library holds its current
  copy and metadata, and a snapshot of the library backup job holds both. The
  [deletion check](#deletion-check) establishes that for every set of items
  before the set is deleted, whether the items were picked one by one or in
  bulk.
- A set chosen in bulk, by a criterion (a year, an album that already existed,
  the result of a search) instead of item by item, is not deleted before the
  offsite copy of [Copies and backup](#copies-and-backup) exists: until then,
  Google Photos is the only copy outside the home of what it holds. A set is
  picked item by item when each of its items was chosen while looking at it; a
  search or a sort by size may serve to find the candidates.
- Nothing is deleted before the first restore rehearsal of
  [Copies and backup](#copies-and-backup) has passed.

The files of the other machine are protected in the same way: a copy of them on
an external disk, apart from the machine's own disk, is not reused before their
import is checked, a snapshot holds them, and the restore rehearsal has passed.
Google Photos never held them, so until the offsite copy exists their only other
copies are then on the disks of pve2.

Turning the Google Photos backup off on the phones was rejected (2026-11-27). It
would remove the cases of [Phone backup](#phone-backup) that leave an item in
Google Photos alone, but the household keeps Google Photos for its convenience.

## Why Google Takeout

No Google Photos API returns a complete library:

- Since 2025-03-31 the Library API lists and returns only the items the calling
  application created
  ([API updates](https://developers.google.com/photos/support/updates)), and the
  Picker API returns what a person selects by hand.
- A photo downloaded through the API keeps its metadata "except the location
  metadata", and a video comes as "a high quality, transcoded version of the
  original"
  ([access media items](https://developers.google.com/photos/library/guides/access-media-items)).

[Google Takeout](https://support.google.com/accounts/answer/3024190) is
therefore the export path. Four of its properties shape the import:

- What was edited in Google Photos (dates, locations, descriptions, favorites,
  album membership) is in a JSON sidecar file beside each media file, not in the
  media file.
- An album is a folder holding copies of files that the year folders also hold.
- Takeout documents no manifest and no item count for an archive. An archive
  behind a download link expires about seven days after it is created and can be
  downloaded five times, which bounds the retries of a failed download.
- A scheduled export of Google Photos alone has a differential option, whose
  archives hold only the difference since the last export. The
  [Google Account Backup](./google-account-backup.md#streams) specification has
  what the Takeout page states about it and what is only reported.

## Placement

Immich runs as a NixOS module in an unprivileged NixOS LXC container on pve2,
`photos-pve2`, built on the [NixOS LXC framework](./proxmox-lxc.md): the
`common`, `proxmox-lxc`, `comin`, and `monitoring` roles, a `photos` role, and a
container resource in the workloads Terraform stack. The container is sized at
Immich's documented recommendation, 4 cores and 8 GB of memory
([requirements](https://docs.immich.app/install/requirements)), with machine
learning enabled and no acceleration device.

The server is available while pve2 is on, by decision (2026-11-23): a phone
whose backup finds no server keeps its photos and uploads them at the next
opportunity. pve2 does not run around the clock, a decision the
[host power guide](../guides/operations/host-power.md#pve2) records.

The module needs no secret: with its default local database and cache, both
reached over Unix sockets, it asks for a secrets file only when the database is
remote (read in the module of NixOS 26.11 and run with Immich 3.4.2). The Immich
accounts and their API keys are created in the web interface and live in the
database.

Decisions:

- **pve2, not pve1.** pve1 had about 1 GB of its 16 GB of memory available on
  2026-11-22, against Immich's minimum of 6 GB. pve2 had 122 GB of memory free
  and 3.5 TB free on `tank-hdd`.
- **A NixOS module, not the Compose stack.** Docker Compose is the deployment
  upstream supports, and it would run on a Debian host: on hl01, which is on
  pve1, or on a new Debian guest, while the lab's direction is away from Debian
  hosts.
- **Its own container, not the NAS container.** The NAS containers are
  privileged, and a web service that parses media files uploaded by every phone
  does not belong in a privileged container.
- **Unprivileged.** The library dataset serves this guest alone, so its mount
  point is owned by the service user's UID as the node sees it (the pinned guest
  UID plus the container's ID map offset), and no other consumer has to agree on
  the ownership. The `photos` role pins that UID, which the module leaves to
  NixOS to assign, and the database's state directory is owned in the same way
  by the guest's Postgres UID.
- **A container, not a VM.** A bind-mounted dataset keeps the library on the
  node's ZFS, where the node's backup job reads it; in a VM the library would
  sit in a virtual disk, out of that job's reach, on a filesystem stacked on
  ZFS. Upstream recommends a full VM for its Docker deployment and advises
  against Docker in LXC, which a native service does not use. The module's
  hardened units start in an unprivileged container with the nesting feature
  that the framework enables, with no setting relaxed (NixOS 26.11, Immich
  3.4.2, Postgres 18.7). A hardening setting that a later version fails on is
  relaxed for that unit alone and recorded here as a deviation. A VM comes only
  if that is not enough, through a revision of this specification: the library's
  bind mount and the node's backup job would need another design there.
- **NixOS 26.11, with the fleet.** Immich 3 is in no stable NixOS release before
  26.11: 25.11 and 26.05 carry 2.7.5, which 26.05 marks as no longer updated. A
  second nixpkgs pin for this guest alone was rejected as a mechanism for a gap
  of weeks.

## Storage

| Data                                      | Where                                                         | Replaceable                                                                                |
| :---------------------------------------- | :------------------------------------------------------------ | :----------------------------------------------------------------------------------------- |
| Originals, profile data, database dump    | `tank-hdd/photos`, bind-mounted as Immich's media location    | No                                                                                         |
| Thumbnails and transcoded videos          | The same dataset                                              | Yes: Immich regenerates them                                                               |
| Postgres data directory                   | A state directory on pve2's root disk (NVMe), bind-mounted    | Yes: restored from the dump                                                                |
| Machine learning model cache              | The container's root filesystem                               | Yes: downloaded again                                                                      |
| Takeout archives, files to import         | `tank-hdd/photos-import`, a `photos-import` share on nas-pve2 | Yes, once their checks have passed: the library and the records dataset hold their content |
| Check records, kept files of the archives | `tank-hdd/photos-records`, a dataset that no share exports    | No                                                                                         |

- The database stays off the library's hard disk and off any network share, as
  the Immich requirements ask. The state directory follows the pattern of the
  NAS containers' state directories
  ([NAS LXC Container](./nas-lxc-container.md)), so it survives a container
  recreation.
- A database dump is written every day into the media location, at Immich's
  default of 02:00, and the last 14 are kept, so one dataset holds everything a
  restore needs: the originals and the metadata. The job runs `pg_dump` as the
  service user, which the module makes the owner of the database, so a dump
  holds one database and no role statements (Immich 3.4.2 on NixOS 26.11, whose
  module still names `pg_dumpall` in a comment). The name of a routine dump
  starts with `immich-db-backup-`; a dump uploaded for a restore and the restore
  point that Immich writes before one sit in the same directory under a prefix
  (`uploaded-`, `restore-point-`). A night that pve2 spends off writes no dump,
  since Immich writes it on a schedule only (read in its source on the main
  branch), and the next snapshot then carries an older one. The dump keeps its
  hour: having pve2 on at that hour is an item of the
  [todo list](./README.md#host-configuration).
- The node declares the library dataset with the mode that the guest sets on
  it, 0700. The module's tmpfiles rule sets it at boot and when a configuration
  switch applies the rules again, and the `photos` role gives the server's unit
  the same mode for its state directory, which systemd would otherwise reset to
  0755 at each start. Immich creates its directories beneath with 0700, so the
  service user alone reads the library (Immich 3.4.2 on NixOS 26.11).
- Immich's own backup feature (FUTO Backups, in Immich 3.4.2) is not used: the
  node's job backs the library up ([Backups specification](./backups.md)), and
  the feature drives restic, which the module does not give the server's unit.
  It keeps its state in Immich's database, an encryption key included, so the
  dump carries it. It writes into the media location (`backups/yucca`,
  `restic-cache`) only once a backup of its own runs, and it changes the dump's
  settings only on an administrator's request (read in its source).
- The container's root disk is 32 GB: the system took 3.0 GB with two
  generations on 2026-12-20, before any model was downloaded.
- The storage template is enabled, with the `Year/Month/Day/Filename.Extension`
  layout under a directory per user, so the originals stay readable without
  Immich and its database. It is a setting of the web interface, which Immich
  keeps in its database: once the `photos` role sets `services.immich.settings`,
  Immich reads its whole configuration from the rendered file and ignores the
  stored one (read in the module of NixOS 26.11 and in Immich 3.4.2), and the
  template moves into the role.
- The staging dataset and its share follow the three coupled declarations of a
  [per-host share](./nas-lxc-container.md#51-adding-per-host-shares). The photo
  guest has no mount of it: the import tool and the check script run on the pve2
  node, as the user that owns the staging files, and reach the server through
  its API over the node's bridge. The archives therefore do not leave pve2, and
  the service that parses every upload never sees them. Each account's API key
  is given to the tools when they run and is not stored on the node.
- The node has no account for the user that owns the staging files, and systemd
  does not start a unit whose `User=` is a numeric ID with no account (observed
  on pve2 on 2026-11-30, with systemd 257: "Failed to determine user
  credentials"). The tools therefore need either an account on the node or a
  unit that starts as root and leaves it for the numeric user before the tool
  starts.

Decisions:

- **The records are not on the staging share.** The staging dataset is exported
  writable to the clients of its share, and any of them could delete what is,
  after a deletion in Google Photos, the last record of what it held. The
  records dataset belongs to the user that runs the checks, and no share exports
  it.
- **No staging mount in the guest.** In an unprivileged guest the owner of the
  staging files is an unmapped user, so the guest could read them only if every
  process on the node could, or through an access rule for the guest's mapped
  user on the dataset. The import tool is an API client and the check script
  reads the backup repository on the node, so neither has to run in the guest.

## Exports and imports

Each Google account has a monthly export schedule of its own. The first archive
of a schedule is the account's whole library, and it is handled in these steps,
one account after the other:

1. Items in the Locked Folder that must be kept are moved out of it: Google's
   [transfer documentation](https://support.google.com/accounts/answer/9666875)
   excludes them, and the export is assumed to do the same.
2. The schedule is set up for Google Photos alone, with its new and updated
   data, every album and every year, as ZIP parts of 50 GB, delivered to the
   account's Drive. The storage plan is enlarged first, since an archive in
   Drive counts toward it
   ([transit](./google-account-backup.md#transit-of-the-takeout-archives)).
3. The pull job of that specification copies the parts to the staging dataset,
   in a directory per account, and tests each one as an archive.
4. Checks 1 and 2 below run on the archives, and the sample of check 4 is
   compared with them. They need no server.
5. The archives are imported into that person's Immich account with
   [immich-go](https://github.com/simulot/immich-go), the tool the
   [Immich documentation](https://docs.immich.app/features/command-line-interface)
   recommends for Takeout, in a release that supports the server's major version
   (0.32.0 for Immich 3), run on the pve2 node, first as a dry run. The import
   applies the sidecar files and recreates the albums that have a title, which
   is the tool's default. No option of the tool that drops a file (of a burst,
   of a RAW and JPEG pair) is used. It includes archived items and the media
   files that have no sidecar (`--include-unmatched`), and leaves out trashed
   items and items shared by a partner (`--include-partner=false`); both options
   differ from the tool's defaults. The tool is needed for the imports only, so
   a pinned release is fetched to the node for them, and the release and the
   checksum of the binary that ran go into the account's record: it is not
   installed as a managed component. Partner sharing is in use between the
   household's accounts (stated on 2026-11-27), so the partner's own export is
   expected to carry such an item, and check 3 confirms it for each one: an item
   that the partner's library account does not hold is imported into the
   receiving account. The accounts share with each other in Immich as they do in
   Google Photos, so each person still sees the items of the partner.
6. Checks 3 and 5 run, and the results go into the account's record, in the
   records dataset. Check 3 stays open for the items that a partner shared until
   the partner's account is imported.
7. Once check 3 is closed, what the library does not hold is extracted from the
   archives into the same dataset: every file that is not a media file, among
   them the sidecar files, which hold what an import tool may not apply, and
   every media file whose content hash the library does not hold. The library
   backup job covers the records dataset. After this step the archives are no
   copy of anything: they stay on the staging share while the space allows, and
   no backup holds them.

Each later archive of a schedule holds what changed in Google Photos since the
one before, and goes through steps 3 to 7 with checks 1 to 3, then through the
metadata step below. Check 5 does not run on it: an album folder of such an
archive is expected to hold the changed items only. These archives bring into
the library, about a month later, what reached Google Photos without passing
through the Immich app ([Phone backup](#phone-backup)) and what the household
edited in Google Photos.

The import alone does not carry an edit to an item that the library already
holds: immich-go skips a file whose content the server has, and only adds the
asset to the albums that the archive lists for it (read in its source at release
0.32.0 on 2026-11-30, not from a run). The metadata step covers the rest:

| Edit in Google Photos                   | The import                                     | The metadata step        |
| :-------------------------------------- | :--------------------------------------------- | :----------------------- |
| An item is added to an album            | Adds the asset to the album                    | Nothing                  |
| An item is removed from an album        | Nothing                                        | Nothing                  |
| The image is edited (a crop, a filter)  | Uploads the edited file as an asset of its own | Nothing                  |
| The description, the date, the location | Nothing                                        | Writes them to the asset |
| The favorite status                     | Nothing                                        | Writes it to the asset   |

The metadata step runs after the import, on every item of the archive. Where the
capture time, the location, the description, or the favorite status of an item's
sidecar differs from the asset that holds its file, it writes the sidecar's
value to the asset through the Immich API. The comparison is the one of the
[deletion check](#deletion-check)'s second condition, and the script of the
export checks runs it: first in a mode that lists the differences and writes
nothing, then, started by a person with the account's API key, in the mode that
writes. The record holds every value that it replaced, with the value before.

Google Photos wins for those four fields (decided on 2026-11-30), because the
household edits there: an edit made in Immich to one of them is overwritten when
the item next arrives in an archive with another value.

Four limits apply:

- An item that a phone uploaded to both services is skipped by the import only
  if Takeout returns the uploaded bytes, which check 4 measures. If it does not,
  no later archive is imported before this specification is revised.
- The library only gains. A removal from an album is not applied, and neither is
  a deletion in Google Photos, which is the intent for a deletion
  ([What goes into the library](#what-goes-into-the-library)).
- An edited image is a second asset, and nothing links it to the original.
- The Takeout page says that a later archive holds the difference since the last
  export, and nothing states whether an edit of the metadata alone puts an item
  into the next one. The deletion check stays the condition for every deletion,
  so an archive that holds less than expected delays a deletion and loses
  nothing.

The files from the other machine are copied to the staging share and imported as
a folder into their owner's account; check 3 applies to them.

Decisions:

- **Partner items are stored once.** Importing them into each account, which is
  the default of immich-go, needs no assumption about the other account, but
  stores every shared item twice.
- **A schedule delivered to Drive, not a one-time export behind download links**
  (2026-11-30, which reverses the choice of the first design). Drive was
  excluded because it shares the storage plan that is nearly full, and a larger
  plan for the month of the first archives removes that reason. A schedule
  brings the later archives with no request, and its first archive is the full
  export that the import needs in any case. The
  [Google Account Backup](./google-account-backup.md#transit-of-the-takeout-archives)
  specification has the costs: the larger plan, a credential on pve2 that reads
  the account's Drive, and the cleanup in Drive.
- **The later archives stay once the phones back up to Immich** (2026-11-30). No
  deletion depends on them, since the deletion check is its condition, and they
  cost the larger plan at each new schedule, the cleanup in Drive, and an import
  every month. They stay because the household edits and organizes in Google
  Photos, and nothing else brings those edits to the library.
- **A metadata step, not the import alone** (2026-11-30). immich-go has no mode
  that refreshes the metadata of an asset that the server holds, so the edits of
  the table would stay in Google Photos and in the sidecar files of the records
  dataset. The step's cost is code that writes to the library, where the checks
  only read.

## Export checks

No single check proves that an export is complete, at full resolution, with its
metadata. Each account passes all five. Checks 1 and 2 and the sample of check 4
precede the import, checks 3 and 5 follow it, and the rest of check 4 is the
first backup of the person's phone, which comes last. One script, which the node
role installs on pve2 as `photo-export-check`, runs checks 1 and 2 and the
sample comparison of check 4, and writes the record. Checks 3 and 5 go into the
same script, and the [deletion check](#deletion-check) runs the same code.

| Check                | Passes when                                                                                                                                                                                                                                                                                                                                                                                         | Does not prove                                     |
| :------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------- |
| 1. Archive integrity | Every part that the export lists (on its page, or in its Drive folder for an archive that was pulled) is present and every ZIP passes its integrity test                                                                                                                                                                                                                                            | That Takeout put every item in the archive         |
| 2. Pairing           | Every sidecar file has its media file in the archive; the media files that no sidecar paired are listed                                                                                                                                                                                                                                                                                             | Anything about an item missing with its sidecar    |
| 3. Import accounting | Every distinct media file of the archive, by its SHA-1 hash, is an asset of the account outside its trash, or is in the record with the reason it was left out; a partner's item counts as left out only once the partner's account holds its content hash, which waits for that account's import                                                                                                   | That the metadata arrived                          |
| 4. Byte identity     | A sample of about twenty files copied from each phone, photos and videos, has the content hashes of the archive's files; then the app's first backup uploads nothing captured before the export was requested that the record does not explain                                                                                                                                                      | Anything about items that are on no device anymore |
| 5. Metadata          | Every album folder of the archive has an album with its item count in the library, or is listed in the record as a warning, which is where an album without a title appears; the favorites have their count; a sample of items edited in Google Photos shows the edited date, location, and description, and holds a motion photo with its video part and an item whose metadata was edited by hand | That every item's metadata arrived                 |

The import applies a sidecar only to the media files that immich-go pairs with
it by name, through four rules (read in its source at release 0.32.0). Two of
them, the one for edited files and the one for duplicates, accept a media file
whose name starts with the sidecar's name, so they can pair a sidecar with the
file of another item and hide a file that is missing. Check 2 pairs by the same
rules and lists the pairs that those two made. A sidecar that only those two
paired gives the check the result `review`: its own media file may be missing,
and a person reads the pair before the import. immich-go lets one sidecar pair
several files, so a sidecar that has its own file can take a second one through
those two rules: the edited copy of the item, whose suffix follows the account's
language, or a file that has lost its sidecar and whose name starts with the
neighbor's. No name rule tells them apart, so check 2 passes both with the pair
in its list, and the second file gets its neighbor's metadata. An archive with
no sidecar fails the check.

Check 4 uses the app's deduplication: it computes a checksum of each local file
and skips the ones the server already holds
([mobile backup](https://docs.immich.app/features/mobile-backup)), so a skipped
file is byte-identical to the one Takeout delivered. Whether Takeout returns the
uploaded bytes of an original-quality item is not documented; this check
measures it.

The sample comes before any phone is enabled, because the documentation
describes no view of what the app is about to upload: without the sample, a
mismatch shows only once every earlier file of the phone was uploaded as a
second copy beside the one of Takeout. If the sample does not match, no phone is
enabled and this specification is revised first, since the matching of the
[deletion check](#deletion-check) depends on the same answer. The sample is
compared for the first time on the probe export of
[the assumptions](#assumptions-the-rollout-verifies), whose album holds the
sampled files, so a mismatch is known before a full archive is requested.

The rest of check 4 is read from the library after the phone's first backup: the
assets of the account that the phone uploaded and that were captured before the
export was requested. An asset record names no device (Immich 3.4.2), so they
are selected by time: added to the library after the import ended, and captured
before that request. Each one goes into the record with what explains it (a
folder that Google Photos did not back up, an item that reached Google Photos
after the export was requested), and one that nothing explains fails the check.

What no check of an export covers: an item that Takeout left out together with
its sidecar and that is on no phone. Only Google Photos still shows it, and the
count comparison of the deletion check is what notices it before it is deleted
there.

## Deletion check

A set of items is deleted from Google Photos only after this check. It runs the
code of the export checks on a small archive, in this order:

1. The items to delete are put in a new album in Google Photos, made for this
   set.
2. That album alone is exported with Takeout, once and behind a download link,
   beside the account's schedule. The archive is downloaded to the staging
   share, and export checks 1 and 2 run on it.
3. The count of items that the album shows in Google Photos equals the count of
   items in the archive, counted by their sidecar files. A difference stops the
   whole set until it is explained: it is how an item that the export left out
   is noticed.
4. Every item of the archive is tested against the three conditions below. An
   item that fails one is removed from the album, and stays in Google Photos.
5. Immediately before the deletion, the count that the album shows is read again
   and equals the count of the items that passed, so nothing was added to the
   album since the export and no failed item is left in it. All the items of the
   album are then deleted in Google Photos, by hand: no Google Photos API
   deletes an item that the calling application did not create. The trash, where
   a deleted item stays for 30 days
   ([delete photos](https://support.google.com/photos/answer/6128858)), is the
   way to undo the deletion. Nobody empties it for at least eight days, the time
   in which the backup job's checks read every pack of the repository once
   ([Backups specification](./backups.md#what-is-verified-and-what-is-not)).

| Condition                  | Passes when                                                                                                                                                                                     |
| :------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| The library holds the copy | An asset has the content hash of the archive's file and is not in the trash, in the library account of the person the item belongs to: the partner's account, for an item that a partner shared |
| The metadata is current    | The asset's capture time, location, description, and favorite status equal those of the item's sidecar file                                                                                     |
| A snapshot holds both      | The newest snapshot of the library backup job holds the asset's file, and its dump is more recent than the asset's last update                                                                  |

The check runs as the owner of the staging files, who cannot read the backup
repository: root alone reads its password
([Backups specification](./backups.md#where-the-data-goes)). The third condition
therefore rests on a listing of the newest snapshot, with its paths and the dump
it holds, that a step run as root writes for the check.

The check reads the library through Immich's API (Immich 3.4.2). The `checksum`
filter of the metadata search finds an asset by its SHA-1 hash, given in
hexadecimal or in base64; the search fields outside its `filter` object are
deprecated since 3.2.0. The asset record carries its owner, its path, its trash
and favorite status, its last update, and its capture time, location, and
description. An edit of the description moves the last update and writes an XMP
file beside the original, whose content does not change.

An item that fails a condition stays in Google Photos until its cause is found,
and the result of every run goes into the records dataset, with the files of the
set's archive that step 7 of [Exports and imports](#exports-and-imports) keeps:
after the deletion, its sidecar files are the last record of what Google Photos
held. For an item that fails the second condition, the metadata step of that
section, run on the set's archive, writes the sidecar's values to the asset, and
the item passes once a snapshot holds a dump made after that.

Limits:

- A file that a phone uploaded to both services has the same hash in the archive
  and in the library only if Takeout returns the uploaded bytes, which export
  check 4 measures. If it does not, such an item is matched by its filename,
  capture time, and dimensions, and the record says that its bytes were not
  compared. Such an item is deleted only after it was compared by eye with the
  copy in the library.
- The export of one album does not say which other albums of Google Photos hold
  the item, so the check does not compare album membership.
- How Takeout delivers a motion photo and an item that was edited in Google
  Photos (one sidecar file or two, one media file or two) is unverified, and it
  decides how step 3 counts them. An item edited in Google Photos stays out of
  the deletion sets until the rollout has read that from an archive.
- The last update was observed to move for an edit of the description made in
  the web interface. A write of the capture time or of the location goes through
  the same code (read in the source of Immich 3.4.2, not from a run).

Decision:

- **A Takeout of the set, not the Picker API.** The
  [Picker API](https://developers.google.com/photos/picker/reference/rest/v1/mediaItems)
  returns the items that a person picks, at most 2000 per session, with the file
  name, the capture time, the dimensions, and the camera. It has no description,
  location, favorite status, size, or hash, and its downloads are those of the
  Library API ([Why Google Takeout](#why-google-takeout)). It could show that an
  item exists in the library, not that the copy and the metadata are current.
  The cost of the Takeout is that the set is downloaded before it is deleted.

## Phone backup

- Every person has an Immich account of their own, and the Immich app on their
  phone backs up the camera folder, plus the folders that person selects, over
  Wi-Fi. The selection includes at least every folder that the Google Photos app
  backs up on that phone: the two selections are compared when the phone is set
  up, and the result goes into the account's record.
- The app is enabled on a phone only after that person's import has passed
  checks 1 to 3 and the sample of check 4 has matched, because the rest of check
  4 is the app's first backup.
- The app reaches the server at the guest's lab name,
  `http://photos-pve2.edge.lab.ferrari.how:2283`, which exists on the home
  network only. The guest takes its address by DHCP on a pinned MAC address with
  a reservation on the gateway, as the other guests do.
- Backup away from home is an idea in the [todo list](./README.md#ideas).
- The Google Photos backup stays enabled on the phones, so each phone runs two
  backup apps, and the [Backup](./README.md#backup) todo items cover the quota.
  Two cases leave an item in Google Photos and not in the library, where a
  deletion in Google Photos then loses it. The [deletion check](#deletion-check)
  finds both before a deletion. Before that, nothing reports them, and the next
  monthly archive brings the item into the library once it is imported
  ([Exports and imports](#exports-and-imports)):
    - The Immich backup of a phone stalls, or pve2 is off, and the file leaves
      the phone before the Immich app uploads it: its owner frees the space of
      what Google Photos has backed up, or deletes the item in the Google Photos
      app, which deletes it from the phone as well.
    - An item reaches Google Photos without passing through a folder that the
      Immich app backs up: an upload from a browser, an item saved from a shared
      album or from a partner, or a folder that someone enables later in the
      Google Photos app alone.

## Versions

The guest's Immich version is the one of the fleet's nixpkgs pin. The app on the
phones updates on its own, and it works with the server's major version and the
one before, while the server works only with clients of its own major version
([upgrading](https://docs.immich.app/install/upgrading)); a server upgrade to a
new major version therefore follows the phones' update.

A stable NixOS release keeps the major version it shipped with (observed with
Immich 2 on 25.11 and 26.05), so the server can end up on a version upstream no
longer updates until the next NixOS release. nixpkgs marks such a version as
vulnerable, which fails the evaluation of the host, and so the flake check, at
the next lock update.

The response to that failure is decided (2026-11-27). The guest's configuration
permits that one package, by its name and version, so the rest of the guest
keeps receiving its updates, and a todo item records the exception with the
NixOS release that ends it. Two events end the exception earlier, by moving the
guest's Immich package to a newer nixpkgs:

- Upstream releases the second major version after the server's: the app on the
  phones then stops working with the server, with no error on the server.
- A vulnerability is published that applies to the way the guest runs the
  server.

Decision:

- **Permit and wait, not a newer nixpkgs from the start.** The module at the
  locked revision has a `package` option that takes Immich from another nixpkgs,
  but it would keep installing the database extensions of the stable release,
  and it has no logic that depends on the package's version, so a newer package
  can fail to start and is tested at every update. The move is also one-way,
  since Immich migrates its database forward: the guest stays on the newer
  nixpkgs until a stable release ships a version at least as new.

Immich does not support downgrades: after an upgrade that migrated the database,
a rollback of the guest's system also needs the dump taken before the upgrade.
The restore rehearsal of [Copies and backup](#copies-and-backup) therefore
precedes an upgrade to a new major version. Every host follows one nixpkgs pin,
so the guest's Immich version changes only when a NixOS release upgrade or a
lock update is merged: the rehearsal is a step before merging one that changes
Immich's major version.

## Copies and backup

| Data                              | Copies                                                                                                                                         |
| :-------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------- |
| Items exported from Google Photos | Google Photos, for what is not deleted there; the library; the backup repository; the offsite copy                                             |
| Files from the other machine      | The library; the backup repository; the offsite copy                                                                                           |
| What the phones capture afterward | The phone, until its owner frees the space; Google Photos, for what is not deleted there; the library; the backup repository; the offsite copy |

The backup is a `restic-backup-photos` job of the backup role on pve2. The
[Backups specification](./backups.md) defines the job (its repository, its
schedule, its retention, and its drill) and holds the verification matrix. This
design asks five things of it:

- It covers the whole media location except the two directories of generated
  content, `thumbs` and `encoded-video`. Immich's
  [backup documentation](https://docs.immich.app/administration/backup-and-restore)
  names the directories that matter: `library`, `upload`, and `profile` for the
  originals, `backups` for the dumps.
- It also covers the records dataset: the check records and what the archives
  hold that the library does not.
- It backs up the dumps that the media location holds, and never waits or fails
  for lack of a new one. It starts an hour after the dump, in the order that
  Immich's backup documentation recommends, the database first and the files
  second: after a restore, the worst case is a file that the database does not
  know. A snapshot can carry a dump that is days old, which costs a restore the
  metadata changed since that dump, and no original.
- Its repository is on another disk than the library.
- It keeps monthly snapshots for a year beside the daily ones: a deletion or a
  corruption that Immich propagates is noticed late, long after seven daily
  snapshots have turned over.

The job runs while pve2 is on, and a run that was missed runs at the next start.

A restore is rehearsed, because the job's monthly restore drill proves that
restic restores a file and not that Immich comes back with its metadata. The
newest snapshot's dump and a sample of originals are restored into a scratch
guest. The rehearsal passes when the scratch server starts, the asset and album
counts of each account equal those of the live server, and the sampled originals
open. It runs before the first deletion in Google Photos and before each upgrade
of Immich to a new major version. Immich keeps a marker file in each directory
of the media location and does not start without it
([system integrity](https://docs.immich.app/administration/system-integrity)),
so a restore recreates the two excluded directories with their markers.

The offsite copy is a copy of the job's repository at the offsite or cloud
destination of the [Backup](./README.md#backup) todo items, which name no
destination yet. It is made and verified like the second copy of the lab's other
restic repositories, which the same items describe.

Decisions:

- **restic, not ZFS replication.** Replication to another pool would copy the
  dataset with less work per run, but the repository checks, the pack reads, the
  restore drill, and their alerts exist for restic only, and irreplaceable data
  is where they matter most.
- **A rehearsal of the metadata, not of the whole library.** A full restore
  would also measure the restore time at the real size, for about 300 GB of
  scratch space and hours of reading from the repository's disk. The job's
  scheduled checks already read the packs that hold the originals.
- **No guard on the age of the dump** (2026-11-27). A job that waited for a
  fresh dump and failed without one was designed and dropped: with no dump, it
  would also leave the new originals without a backup, which is worse than the
  stale metadata it prevents. It also needed something to write a dump after
  every night that pve2 spent off, and each way to do that added a mechanism (a
  timer with an API key in the guest, a call from the node's job, a dump every
  hour). The [deletion check](#deletion-check) already refuses a snapshot whose
  dump is older than an item's last change, so a stale dump delays a deletion
  and loses nothing.
- **A copy outside the home is part of this design.** Google Photos does not
  count as one, because items are deleted there. Until the offsite copy exists,
  every copy the lab holds is in one machine, pve2, and an item deleted from
  Google Photos has no copy elsewhere.

## Monitoring

- An HTTP probe of the monitoring backends on
  `http://photos-pve2.edge.lab.ferrari.how:2283/api/server/ping`, which answers
  with a success status and without authentication (Immich 3.4.2). The probe
  uses the backends' existing HTTP module, which checks for that status and not
  for the body. It tells that the server answers, and the next item covers the
  services behind it.
- The guest imports the `monitoring` role and joins the NixOS containers group
  of the Ansible inventory, from which the backends derive their scrape targets.
  The group turns the scrape off, because the NAS containers import no
  `monitoring` role, so the guest's host variables turn it on again with
  `enable_prometheus_node_exporter_scraping`. The systemd unit rules of the
  [Monitoring Alerting specification](./monitoring-alerting.md) then cover the
  Immich server, the machine learning service, Postgres, and the cache. The
  module restarts the server and the machine learning service when they fail, so
  a crashing one shows in the restart rules (`SystemdUnitRestartLooping`,
  `SystemdUnitRestartingFrequently`), not in `SystemdUnitFailed`.
- A warning when the newest dump that the backup job found is older than three
  days, through the watched file of the job
  ([Backups specification](./backups.md#what-is-backed-up)). It tells that dumps
  stopped, whether Immich's job broke or pve2 is off at the dump's hour.
- The backup job's rules and exporter come with its declaration in pve2's
  `restic_backup_jobs`, from which the set that the coverage alert expects
  derives.
- The pull of the archives, an export that is overdue, and an archive that waits
  for its import are reported by the rules of the
  [Google Account Backup](./google-account-backup.md#monitoring) specification.

While pve2 is off, the probe, `ResticExporterDown`, and `ExpectedBackupMissing`
fire, as the node's own alerts do; whether a host that is off on purpose keeps
them firing is the decision the pve2 BMC item of the
[todo list](./README.md#monitoring-and-alerting) records. The rules on the job's
step timestamps and on the dump's age compare series of the node's own exporter,
which are absent while it is off, so they are silent until pve2 is on again.

Not covered: a phone that stopped backing up, which Android's battery
optimization can cause without any error on the server. It is an item of the
[todo list](./README.md#monitoring-and-alerting).

## Assumptions the rollout verifies

The design rests on these. The rollout takes the rows of the
[status table](#implementation-status) in order: a row whose details say what it
comes with, or which todo item does it, is done with that. The rows that need no
archive from Google come first, so the guest and its backup do not wait for the
credentials of the [Google Account Backup](./google-account-backup.md). Each
assumption is verified before the row that depends on it:

- How a dump, which holds one database and no roles ([Storage](#storage)),
  restores into a guest whose module has already created the role, the database,
  and the extensions: read from the first restore rehearsal. It restores through
  Immich's maintenance mode, in the web interface, which writes a restore point
  first and returns to it when the restored database fails its checks (read in
  the source of Immich 3.4.2). The command line restore of Immich's backup
  documentation asks for a server that has never run.
- immich-go treats an item that the library already holds as its source says
  ([Exports and imports](#exports-and-imports)), observed on the first later
  archive. Three more things are read from that archive: whether an edit of the
  metadata alone put an item into it; whether it holds every item that reached
  Google Photos since the first archive, which
  [one report](https://support.google.com/photos/thread/470148158) disputes for
  the items that are in no album; and whether a one-time export, such as the
  album of a deletion check, moves the point from which it starts, read by
  exporting a small album once between the two archives, after an item was
  added. Google names that point "your last successful backup" and does not
  define it ([streams](./google-account-backup.md#streams)).
- Whether the trash of Google Photos counts toward the storage quota, which
  Google states for Drive and Gmail only: read from the account's storage figure
  after the first set that passed the [deletion check](#deletion-check) is
  deleted.

Those about Takeout are read from a probe export before the first schedule is
set up: a small album that holds the files of check 4's sample, a motion photo,
and an item edited in Google Photos, exported once behind a download link and
once to Drive. It needs no guest and no credential, and the archive checks run
on it as on a full archive:

- Takeout returns the bytes that a phone uploaded, which the sample of export
  check 4 measures.
- How Takeout delivers a motion photo and an item edited in Google Photos.
