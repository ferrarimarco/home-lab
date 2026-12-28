# Design Spec: Google Account Backup

## Implementation Status

| Component / Feature     | Status      | Details                                                                                                    |
| :---------------------- | :---------- | :--------------------------------------------------------------------------------------------------------- |
| **Probe export**        | **Missing** | Shared with the [Photo Library](./photo-library.md#assumptions-the-rollout-verifies); needs no credential. |
| **OAuth client**        | **Missing** | Waits on the lab's Google Cloud project ([CI/CD](./README.md#cicd-infrastructure-as-code-and-gitops)).     |
| **Credentials on pve2** | **Missing** | No vault variable exists yet, and no account has given its consent.                                        |
| **Accounts dataset**    | **Missing** |                                                                                                            |
| **Archive pull**        | **Missing** |                                                                                                            |
| **Takeout schedules**   | **Missing** | Two per account; none set up.                                                                              |
| **Drive mirror**        | **Missing** |                                                                                                            |
| **Mail backup**         | **Missing** |                                                                                                            |
| **Accounts backup job** | **Missing** | Defined in the [Backups specification](./backups.md).                                                      |
| **Monitoring**          | **Missing** | The series of the pull come with the pull, the rules after the backup job ([Monitoring](#monitoring)).     |

## Goal

Keep in the lab a copy of what the household's Google accounts hold, fetched
without a person wherever Google allows it, with credentials that can read the
accounts and change nothing in them.

## Scope

How the data of each product leaves Google and reaches pve2, the credentials
that the lab holds for it, where the copies are kept and for how long, their
backup, and what is monitored. What happens to the Google Photos archives once
they are on pve2 (their checks, the import, the deletions in Google Photos) is
the [Photo Library](./photo-library.md) specification. The procedures (the
consent, setting up a schedule, the cleanup in Drive) belong in an operations
guide written with the rollout.

Account names, people's names, and directory names that carry them stay out of
the repository.

The household has two accounts, which share one storage plan of 200 GB (stated
on 2026-11-30; a third account may join). Gmail, Drive, and Google Photos all
count toward it. The account that holds most of the photos was at 93% of its
quota on 2026-11-23.

## Streams

Each account has four streams (decided on 2026-11-30):

| Stream          | What it carries                                             | How it reaches pve2                                                                                  | How often             |
| :-------------- | :---------------------------------------------------------- | :--------------------------------------------------------------------------------------------------- | :-------------------- |
| Photos          | Google Photos                                               | A scheduled Takeout export of Google Photos alone, with its new and updated data, delivered to Drive | Monthly, pulled daily |
| Mail            | Gmail                                                       | [Got Your Back](https://github.com/GAM-team/got-your-back), a client of the Gmail API                | Nightly               |
| Drive           | The files of My Drive                                       | A mirror made with [rclone](https://rclone.org/drive/)                                               | Nightly               |
| Everything else | The other products of the account (calendar, contacts, ...) | A scheduled Takeout export of those products, delivered to Drive                                     | Monthly, pulled daily |

What Google offers shapes them (read on 2026-11-30):

- No API requests a Takeout export or returns its archives for these products:
  the scopes that the documentation of the
  [Data Portability API](https://developers.google.com/data-portability/user-guide/scopes)
  listed cover none of Photos, Drive, Gmail, the calendar, and the contacts.
- The Takeout page offers a scheduled export every month or every two months,
  and a schedule runs for one year (read on the page by an account owner on
  2026-11-30). Google's
  [help article](https://support.google.com/accounts/answer/3024190) lists only
  the two months, and says that the first archive is created immediately.
- Every archive of a schedule is a full export, with one exception that the page
  offers when Google Photos is the only product selected: a differential option.
  Google's [announcement](https://support.google.com/photos/thread/438190838) of
  it says that the first export of such a schedule "contains all your selected
  photos and albums" and that the next ones hold the items "uploaded, backed up,
  created, or edited since your last successful backup", which it does not
  define. This is why an account has two schedules.
- Takeout exports no time frame, for any product, so nothing but that option
  makes an archive smaller than the selection.
- An account enrolled in the Advanced Protection Program has no scheduled
  exports, so enrolling one ends its two Takeout streams.

Decisions:

- **Drive through a client, not through Takeout.** A Takeout export of Drive is
  a full copy every month, delivered into the storage that it copies. The mirror
  transfers what changed.
- **Mail through the Gmail API, not through Takeout or IMAP.** A Takeout export
  of Gmail is the whole mailbox every month. IMAP has no read-only access
  ([Credentials](#credentials)).
- **Takeout for everything else.** The remaining products are many and small,
  and a client for each one is not worth its credential. Their sizes are read on
  the Takeout page before the schedule is set up.
- **Monthly**, the shortest interval that the Takeout page offers.

## Transit of the Takeout archives

The archives of both schedules are delivered to the account's own Drive ("Add to
Drive"), and a pull job on pve2 fetches them from there:

- The job runs daily. With the account's Drive token it lists the folder that
  Takeout writes to, and copies the parts that pve2 does not hold yet, comparing
  each copy with the size and the MD5 hash that Drive reports for the file.
- Nothing states when Takeout has finished writing an export, so the job treats
  an export as complete when two listings a day apart are equal. It then tests
  every part as an archive, with the code of the photo library's
  [check 1](./photo-library.md#export-checks), whose count of parts is that
  listing.
- A complete Photos export goes to the staging dataset of the photo library, in
  the directory of its account, where that specification's steps take over. An
  export of the other schedule goes to the accounts dataset
  ([Storage](#storage)).
- The job deletes nothing in Drive, which its token could not do
  ([Credentials](#credentials)). Once it reports an export as complete and
  tested, the account's owner deletes the parts in Drive and empties the trash:
  only the owner of a file can trash it
  ([delete files](https://developers.google.com/workspace/drive/api/guides/delete)),
  and a file in the trash still counts toward the storage until it is deleted
  for good, 30 days later if nobody empties the trash
  ([Drive storage](https://support.google.com/drive/answer/2375102)).

An archive in Drive counts toward the storage of the plan
([help article](https://support.google.com/accounts/answer/3024190)), and two
consequences follow:

- The first archive of a Photos schedule is the whole library of its account,
  which the plan has no room for. The plan is therefore enlarged for the month
  in which the first archives are created, pulled, tested, and deleted (decided
  on 2026-11-30). A change of plan takes up to 24 hours to apply, and a return
  to the smaller one takes effect at the end of the billing cycle
  ([change your plan](https://support.google.com/googleone/answer/6374282)). A
  schedule ends after one year and its owner sets it up again by hand. The new
  schedule starts with a full archive, so the plan is enlarged again for that
  month, every year.
- Each later archive holds a month of photos a second time, until it is deleted
  from Drive. The warning of [Monitoring](#monitoring) asks for that cleanup.

Nothing states what Takeout does when the plan has no room for an archive (read
in Google's help pages on 2026-12-25), and the rollout does not provoke it: an
account at its limit can neither "send or receive emails in Gmail" nor back up
to Google Photos
([manage your storage](https://support.google.com/drive/answer/6374270)). The
larger plan keeps the first archives away from that limit, and the warning on an
overdue export ([Monitoring](#monitoring)) reports an archive that never
arrived.

Decisions:

- **Drive, not download links.** A download link needs a signed-in browser for
  every part, an archive behind one expires in about seven days, and it can be
  downloaded five times. Links stay the way for a one-time export, such as the
  album of the photo library's deletion check, and for an archive that the plan
  has no room for.
- **Not another storage provider.** Takeout also delivers to Dropbox, OneDrive,
  and Box. An account there that holds nothing else would take a credential that
  reaches no Google account and can delete what it pulled. The photos would pass
  through a second provider unencrypted, and the first archive would need paid
  space there as well.
- **No service account for the folder.** A service account that reads only the
  shared Takeout folder would be the narrower credential, but the Drive token is
  at rest for the mirror in any case, and rclone documents service accounts for
  Google Workspace domains only.
- **No cleanup from the lab.** Trashing an archive takes the full `drive` scope,
  which the rule of [Credentials](#credentials) excludes.
- **No cleanup by a script inside the account, in this iteration.** A script
  that Google runs in the account needs no credential outside it, but it deletes
  by age: an archive that it deletes before pve2 pulled it is not exported
  again, since the next one starts from the last successful export. What a later
  archive holds is unverified, and the choice waits for the first one.

## Credentials

Nothing at rest in the lab can change or delete anything in a Google account
(decided on 2026-11-30), so nothing that happens to the lab can destroy the copy
that Google holds:

| Credential at rest on pve2       | Scope            | Used by                          |
| :------------------------------- | :--------------- | :------------------------------- |
| Drive token, one per account     | `drive.readonly` | The archive pull and the mirror  |
| Mail token, one per account      | `gmail.readonly` | The mail backup                  |
| The OAuth client's ID and secret | None             | Every tool that presents a token |

- The tokens belong to an OAuth client of the lab's own, in its Google Cloud
  project. rclone's shared client "will stop working during 2026"
  ([making your own client ID](https://rclone.org/drive/#making-your-own-client-id)),
  and no shared client exists for the mail scope.
- Both scopes are in Google's restricted class. The client is of the external
  type and published without verification: a client left in testing loses every
  grant after seven days
  ([audience](https://support.google.com/cloud/answer/15549945)), and an
  unverified one shows a warning at consent and takes at most 100 users.
- Both owners agreed to tokens that read their Drive and their mail (stated on
  2026-11-30). The owner of an account gives the consent once per token, in a
  browser, and the token goes into the untracked vault. Ansible renders the
  credentials on pve2 in files that root alone reads, as it does for the
  passwords of the restic repositories. Two vault variables hold them:
  `vault_google_oauth_client` (the ID and the secret) and
  `vault_google_accounts` (for each account, its directory name and its two
  tokens), so the inventory names no account.
- A token stops working when its owner revokes it, when it was not used for six
  months, and, for the mail token, when the account's password changes
  ([OAuth 2.0](https://developers.google.com/identity/protocols/oauth2)). The
  job that uses it then fails, which the rules of [Monitoring](#monitoring)
  report, and a new consent replaces it. Revoking both tokens, on the page of
  the account that lists the applications with access, is the response to a
  compromise of pve2.

Decisions:

- **Tokens at rest, not given at each run.** The photo library gives its Immich
  API keys to the tools when a person runs them. The same choice here would put
  a person behind every nightly run.
- **No IMAP.** The one scope that Gmail accepts for IMAP,
  `https://mail.google.com/`, also sends and permanently deletes mail
  ([IMAP and OAuth](https://developers.google.com/workspace/gmail/imap/xoauth2-protocol),
  [Gmail scopes](https://developers.google.com/workspace/gmail/api/auth/scopes)).
  An [app password](https://support.google.com/accounts/answer/185833) "gives a
  less secure app or device permission to access your Google Account".
- **The imports stay with a person.** The Immich API keys are not stored on the
  node ([Photo Library](./photo-library.md#storage)), so an archive is pulled
  and tested unattended, and imported by a command that a person starts.

## Placement

The three jobs (the archive pull, the mirror, the mail backup) run on the pve2
node as systemd timers that Ansible renders, on the pattern of the backup role
([Backups specification](./backups.md#what-is-backed-up)): a run that was missed
while pve2 was off runs at the next start, each job reads its credentials from a
root-only file, and each exports the time of its last successful run through the
node exporter's textfile collector. The tools themselves run without root, as
the user that owns the datasets, as the archive checks of the photo library do
([Photo Library](./photo-library.md#storage)).

- rclone comes from the Debian package of the node (1.60.1 on Debian 13, read on
  2026-11-30), and the job's preflight runs it once with the options that the
  job relies on, so a package too old for them fails the apply with rclone's own
  error.
- Debian does not package Got Your Back. The node runs a pinned release of it in
  a Python environment of its own, built as the one of the restic exporter is.

Decision:

- **The node, not a NixOS guest.** nixpkgs carries a current rclone and Got Your
  Back, and the lab's direction is toward NixOS. No NixOS host receives a secret
  yet, though (the NAS spec designs the first mechanism, for the
  [Samba password](./nas-lxc-container.md#73-password-automation)), while the
  node already has the datasets, the credential files from the vault, and the
  backup role's units and metrics.

## Storage

| Data                                             | Where                                                                            |
| :----------------------------------------------- | :------------------------------------------------------------------------------- |
| Photos archives                                  | The staging dataset of the photo library, `tank-hdd/photos-import`               |
| Mail, the Drive mirror, the archives of the rest | `tank-hdd/google-accounts`, a directory per account, readable by its owner alone |

- No share exports the accounts dataset. It is read on the node.
- The mail copy holds one file per message and an index of the labels. It only
  grows: Got Your Back removes no local message when one is deleted in Gmail
  (read in its source at release 1.97, not documented).
- The mirror follows Drive, deletions included, and leaves out the folder that
  Takeout writes to. A document in one of Google's own formats has no file to
  download: rclone exports it to the Office format of its kind, which is a
  conversion. What others shared with the account is not in My Drive and not in
  the mirror.
- The dataset keeps the two newest exports of the other products for each
  account. An older one is removed once a newer one has passed its test.

Decision:

- **A mirror with its history in the backup, not a copy that only grows.** A
  copy that never deletes keeps every file under each name and place it ever
  had. The backup job's snapshots are the history instead: daily for a week and
  monthly for a year ([Backup](#backup)). A deletion in Drive that is noticed
  more than a year later is lost.

## Backup

The accounts dataset is backed up by a `restic-backup-accounts` job of the
backup role on pve2. The [Backups specification](./backups.md) defines the job
and holds the verification matrix. This design asks three things of it:

- Its repository is on another disk than the dataset.
- It keeps monthly snapshots for a year beside the daily ones, which is the
  mirror's history.
- Its repository gets an offsite copy with the lab's other repositories
  ([Backup](./README.md#backup) todo items).

The Photos archives are not in its set: the photo library's backup job covers
what they hold.

## Monitoring

- **A failed run.** The systemd unit rules of the
  [Monitoring Alerting specification](./monitoring-alerting.md) cover the units
  of the three jobs on the node. A token that stopped working shows as a failed
  run.
- **A job that stopped.** A warning when the last successful run of a job is
  older than two days.
- **An export that is overdue.** A warning when the newest export that the pull
  completed for an account and a schedule is older than 35 days. It reports a
  failed export, an archive that never reached Drive, and the end of a schedule,
  which nothing else announces.
- **A cleanup that is pending.** A warning when an export that pve2 holds
  complete and tested is still in Drive three days later.
- **An import that is pending.** A warning when a complete Photos export has
  waited seven days for its import.

The pull exports the series of the last three, with the account's directory name
as a label. That name stays in the monitoring backends, and no committed rule
names an account. While pve2 is off, the rules on the age of a run fire, as the
backup staleness rules do ([Photo Library](./photo-library.md#monitoring)).

Not covered: a product that Google adds to the accounts later and that the
schedule of the other products does not select.

## Assumptions the rollout verifies

The design rests on these. The rollout takes the rows of the
[status table](#implementation-status) in order, a row whose details say what it
comes with being done with those rows, and each assumption is verified before
the row that depends on it. The first three are read with the probe export,
before a schedule is set up: a small album exported once to Drive, then a small
export of another product to Drive, which shows what a second export does to the
folder:

- The folder that Takeout writes to in Drive: its name, whether later exports
  reuse it, how the parts are named, and whether a Photos export and an export
  of the other products can be told apart there.
  [One account](https://github.com/kelchm/home-lab/issues/781) of such a
  schedule reports a single `Takeout` folder that the exports of every product
  share, with part names that do not tell the products apart.
- Whether an archive in Drive expires, as one behind a download link does: the
  seven days of the help article name no delivery. The probe's archive stays in
  Drive and is read again after eight days. The answer is due before the Archive
  pull row, since pve2 is not always on to pull.
- Which deliveries the Takeout page allows for a schedule, and whether a Photos
  schedule can be limited to some albums, read on the page while the probe is
  requested.
- The first archive of a Photos schedule is the whole library.
- rclone 1.60.1 lists and downloads from today's Drive API with the lab's client
  and the read-only scope, from a configuration that it cannot write. The same
  account reports that Drive refuses the download of a large generated archive
  until the client acknowledges its abuse warning, which a probe archive is too
  small to show: it is read on the first full archive.
- Got Your Back backs up a mailbox with the read-only authorization alone, and
  leaves the local copy of a message that was deleted in Gmail.
- A published, unverified client keeps its grants for the two restricted scopes
  beyond a week.
- Whether Terraform can declare the OAuth client, or the console creates it.
- The sizes of the mail, of Drive, and of the other products of each account,
  against the room on the disk of the backup repository: read on the Takeout and
  storage pages of each account, before the rest of the rollout.
