# Podmaz for Lyrion Music Server

Listen to Slovak and Czech podcasts from [Podmaz](https://podmaz.sk) on your
Squeezebox players through Lyrion Music Server (LMS, formerly Logitech Media Server).

## Disclaimer

This is an independent, **unofficial** project. It is not affiliated with, endorsed
by or sponsored by Podmaz or Bauer Media Slovakia. "Podmaz" and its logo are
trademarks of their respective owners and are used here only to describe the
service this plugin works with.

Podmaz has no public API - the plugin reads the public podmaz.sk web pages, and
episodes are streamed directly from each podcast's public RSS feed. It may stop
working at any time if Podmaz changes its website. All podcasts belong to their
authors; please use the plugin for personal listening only, in line with the
[Podmaz terms of use](https://podmaz.sk/vseobecne-podmienky-pouzivania-webovych-stranok).

## Features

- **Search** podcasts
- **Favourite podcasts** - add any podcast to your favourites, and see the
  **new episodes** of all of them in one list
- **Top podcasts**, **Most listened** and **Newest** lists
- **Categories** with sub-categories
- Episodes with date and duration, played straight from the podcast's RSS feed
- Slovak, Czech and English user interface

Long lists are shown 100 podcasts at a time, with a "More" item at the end.

## Installation

Requires LMS 8.0 or newer.

### From the repository URL (recommended)

1. In the LMS web interface open *Settings → Manage Plugins*.
2. At the bottom of the page, under *Additional Repositories*, add

   ```
   https://raw.githubusercontent.com/majko96/lms-plugin-podmaz/main/public.xml
   ```

3. Click *Apply*, then find **Podmaz** in the list of plugins, tick it and click *Apply* again.
4. Restart LMS when asked. Podmaz appears under *Apps* (or *Radio*, depending on your interface).

New versions then show up as updates in *Manage Plugins*.

### Manually

1. Copy the contents of `src/` into a `Plugins/Podmaz` folder in your LMS data
   directory (for example `/var/lib/squeezeboxserver/Plugins/Podmaz` on Debian
   or Raspberry Pi OS). The folder must be named `Podmaz`.
2. Restart LMS.

## Releasing

`./release.sh <version>` sets the version, builds `dist/Podmaz-<version>.zip`,
writes its SHA1 into `public.xml`, commits, tags, pushes and creates the GitHub
release (needs the GitHub CLI `gh`).

## If the website changes

All parsing of podmaz.sk lives in `src/API.pm` (regular expressions on the HTML of
the list, category and podcast pages). If lists come back empty after a Podmaz
redesign, that is the place to look.

## License

Released under the GNU General Public License v2 (GPLv2). Podcast content belongs to its authors.
