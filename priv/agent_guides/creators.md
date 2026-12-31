# Creators and recipients

Use this to add a publisher or a creator, then their catalogs, groups, and
pieces. Read it before the first write. Authentication, `dry_run`, and error
shape are in the overview.

A publisher is a creator whose recipient has `recipient_type_id` 1. There is
no publishers table.

## API reference keys

Every create needs `api_ref`: 3 to 128 characters of lowercase letters,
digits, `.`, `_`, or `-`, starting with a letter or digit. Sending the same
key again returns the existing row and writes nothing unless you pass
`on_existing: "update"`.

Suggested shape: `pub-2610-north_shore.creator`,
`pub-2610-north_shore.catalog`, `pub-2610-north_shore.group`,
`pub-2610-north_shore.ep1`.

`api_ref` cannot be changed later. `split_code` is generated. Do not send
`user_id`, `split_code`, or `price` / `price_default` / `tiqit_classes` on a
creator, catalog, group, or piece write. A price field there is
`422 price_not_writable`. New catalogs, groups, and pieces still receive the
app's default tiqit classes. Read them with
`GET /api/admin/tiqit_classes?catalog_id=`, `content_group_id`, or
`content_piece_id`. Change prices with `POST`, `PATCH`, and `DELETE` on
`/api/admin/tiqit_classes`, or `POST /api/admin/tiqit_classes/bulk`. See
`?topic=content_groups`, section "Tiqit prices".

## Create a creator and its recipient

`POST /api/admin/creators` creates the creator and its primary recipient in
the same call. The token's admin user owns the recipient. That call is
unchanged for callers who only need one publication.

```json
{
  "api_ref": "pub-2610-north_shore.creator",
  "name": "North Shore",
  "bio": "Stories from the harbor.",
  "dry_run": true,
  "recipient": {
    "site_url": "https://northshore.example",
    "description": "A publisher",
    "message": "Thanks for reading.",
    "recipient_type_id": 1
  }
}
```

`recipient.api_ref` is stored on that primary recipient. `is_primary` is
true. `dry_run` previews the same `api_ref`, `is_primary`, `name`, and
`site_url` a real create would save. Sending those keys again returns the
same creator and recipient. A `recipient.api_ref` that already belongs to
another recipient is `422 api_ref_conflict`.

`recipient_type_id` defaults to 1. `GET /api/admin/creators` keeps
`recipient` (the primary) and adds `recipients`. Each catalog includes
`recipient_id`.

`POST /api/admin/recipients` is only for a recipient that has no creator.
The same approval rules apply. `split_code` is on the read, never the write.

## Several publications under one creator

A media company is one creator. Each sister publication is a recipient with
its own ledger, `split_code`, tip jar, and Sponster bar. Exactly one
recipient is primary. `creators.recipient_id` still points at that primary.

`POST /api/admin/creators/:id/recipients` adds the next one. `api_ref` is
required. The same key returns the existing row. `dry_run` is supported.
The new row is approved, owned by the token's admin user, and gets a
generated `split_code`. It is not primary.

```json
{
  "api_ref": "cities-west.phg",
  "name": "Phoenix Home & Garden",
  "site_url": "https://phgmag.com"
}
```

`PATCH /api/admin/creators/:id/recipients/:recipient_id` updates it. Send
`is_primary: true` to make it the primary. You cannot clear the primary
flag directly. Archive with
`POST /api/admin/creators/:id/recipients/:recipient_id/archive`. Delete with
`DELETE` on that path. Archive returns `409 has_dependents` when the
recipient has ledger entries. Delete returns `409` when it has ledger
entries or catalogs still point at it. Both return `422 primary_recipient`
when it is still the primary and another publication exists.

Give a catalog `recipient_id` on create or update. Omit it on create and the
catalog uses the primary. A recipient from another creator is `422`. Tiqit
revenue from that catalog's groups and pieces posts to that recipient's
ledger. Tips and Sponster revenue already post to the recipient named by
the widget's `split_code`.

Cities West Media, with one catalog on each publication:

```json
{
  "api_ref": "cities-west.creator",
  "name": "Cities West Media",
  "recipient": {
    "api_ref": "cities-west.phoenix-magazine",
    "name": "PHOENIX Magazine",
    "site_url": "https://phoenixmag.com"
  }
}
```

Then `POST /api/admin/creators/:id/recipients` for Phoenix Home & Garden, and
one catalog each:

```json
{
  "api_ref": "cities-west.phoenix-magazine.catalog",
  "name": "PHOENIX Magazine",
  "url": "https://phoenixmag.com",
  "type": "catalog",
  "group_type": "section",
  "piece_type": "article",
  "recipient_id": 101
}
```

```json
{
  "api_ref": "cities-west.phg.catalog",
  "name": "Home & Garden",
  "url": "https://phgmag.com",
  "type": "catalog",
  "group_type": "section",
  "piece_type": "article",
  "recipient_id": 102
}
```

Use the recipient ids from the create responses. `name` is at most 30
characters.

## Catalogs, groups, and pieces

1. `POST /api/admin/creators/:id/catalogs` with `name`, `url`, `type`,
   `group_type`, `piece_type`, and `api_ref`. `name` is at most 30 characters.
2. `POST /api/admin/catalogs/:id/content_groups` with `title` and `api_ref`.
   Leave `feed_auto_sync` off unless you want the daily job.
3. `POST /api/admin/content_groups/:id/pieces` with `title`, `api_ref`, and
   optional `date_published` (defaults to today), `description`, `length`,
   `media_type`, `youtube_id`, `file_url`, `external_id`.

`POST .../pieces/reorder` takes `piece_ids` for every active piece in the new
order. Archive with `POST /api/admin/content_pieces/:id/archive`. A delete
returns `409` when the piece has a purchase or is archived. A catalog or
group delete returns `409 has_dependents` while groups or pieces still exist;
`dry_run` lists the counts.

Send `image_url` (http or https) on `PATCH /api/admin/creators/:id`,
`/catalogs/:id`, `/content_groups/:id`, or `/content_pieces/:id` to set or
replace the image. The file is downloaded and stored under a new name, so
the public URL changes even when the source URL differs only by a query
string. Sending the same source URL again leaves the stored file in place.
`GET` on each of those returns `image_url` as an absolute URL.
`dry_run` adds `differences.image` with `current` (the stored absolute URL,
or null) and `requested` (the URL you sent) and does not download. A URL
that is not http(s) is `422`. On a real update, a failed download or a file
that is not an image is `422`. Files over 5 MB are resized. Do not upload
multipart. `graphic_url` on a recipient is stored the same way.

A content pack replaces an existing image when `mode` is `update` and
`content_group.image_url` or a piece `image_url` is a different URL from the
one already stored. The same URL is kept, so a feed sync does not store
another copy. Create still skips piece art that matches the group image or
is shared by several pieces.

Episode thumbnails, descriptions, and the open-in-tab control are content-group
settings. Read `GET /api/admin/agent_guide?topic=content_groups`, section
"Display settings". Turn thumbnails on with
`PATCH /api/admin/content_groups/:id` and `{"show_piece_thumbnails": true}`.
Catalogs and pieces have no display toggles. A new group starts with
thumbnails off. The widget already draws the episode image when that flag
is true.

## Widget appearance

`ad_strip_theme`, `tip_jar_theme`, and `arqade_theme` are each `light`, `dark`,
or `system`. The default is `system`: the widget follows the viewer's saved
theme, then their device. Light is only the fallback when a surface cannot
follow the viewer.

`PATCH /api/admin/creators/:id` writes them. `GET` returns them on the full
creator. A content group may set its own `arqade_theme`; null inherits the
creator. An embed URL that already passes `force_theme=light` or
`force_theme=dark` still wins, so that parameter is optional.

```json
{"ad_strip_theme": "dark", "tip_jar_theme": "light", "arqade_theme": "system"}
```

Official embed scripts no longer append `force_theme=light`. A host that
must pin one theme can set `data-force-theme="light"` or `"dark"` on the
embed marker.

## Embeds

`GET /api/admin/creators/:id/embeds` keeps top-level `split_code`,
`referral_code`, `widgets.sponster_bar`, and `widgets.insta_tip` for the
primary recipient. `recipients` lists every active publication with its own
`split_code`, `referral_code`, `sponster_bar`, `insta_tip`, and the catalogs
that post to it. Paths stay relative, such as `/widgets/ads_ext/:split_code`
and `/widgets/arqade/creator/:id`. Script paths are
`/sponster-tipjar-widget-ext-script.js` and
`/tiqit-arqade-widget-script.js`. The page that embeds them supplies the host.

The scripts set the iframe's `color-scheme`. A page that writes its own
`<iframe>` around a widget path must set it too, or the browser paints an
opaque box behind the widget. Match the widget's theme: `light` or `dark` when
the creator, content group, or `force_theme` pins one, and `light dark` for
`system`:

```html
<iframe src="https://qadabra.app/widgets/arqade/group/12"
        style="width: 100%; height: 640px; border: 0; color-scheme: light dark"></iframe>
```

To follow later theme changes, listen for the widget's
`{"type": "qadabra_widget_color_scheme", "scheme": "light"}` message and copy
`scheme` to `iframe.style.colorScheme`.

The Arqade and tip jar widgets also report how tall their content is, as
`{"type": "qadabra_widget_height", "height": 412}`, whenever it changes. The
Arqade script fits its iframe to it. A hand-written iframe can do the same; start
at 720px, which is also what the group, catalog, and creator pages report because
they scroll inside the iframe:

```html
<script>
  window.addEventListener("message", (event) => {
    if (event.origin !== "https://qadabra.app") return
    if (event.data?.type !== "qadabra_widget_height") return
    const height = Number(event.data.height)
    if (!(height > 0)) return
    for (const iframe of document.querySelectorAll("iframe")) {
      if (iframe.contentWindow === event.source) iframe.style.height = `${height}px`
    }
  })
</script>
```

## RSS

`strip_patterns` remove those exact phrases from descriptions.
`drop_patterns` skip a piece whose title contains one of them,
case-insensitive. They are not stored.

`POST /api/admin/content_groups/rss_imports` with `dry_run: true` reports
`kept`, `dropped`, and `cleaned`. A later `POST /api/admin/content_groups/:id/sync`
refreshes audio URL, duration, and episode fields only, so a description you
edited stays. Send `refresh_existing: true` when you also want titles and
descriptions replaced from the feed. Pass `api_ref` on the import to make a
rerun hit the same group.

## YouTube

`GET /api/admin/youtube/preview?input=` and
`POST /api/admin/content_groups/youtube_imports` use the app's YouTube
client. A missing `YOUTUBE_DATA_API_KEY` is `503 youtube_unavailable`.

The group is matched by `api_ref`. Pieces are matched by `external_id` (the
video id), so a rerun does not duplicate them. `feed_auto_sync` stays off
unless you set it. Send `catalog_id`, `api_ref`, and `input` (channel or
playlist URL).
