package Plugins::Podmaz::API;

# Reads the podcast catalogue from podmaz.sk. Podmaz has no public API, so its
# HTML pages are parsed; episodes come from each podcast's RSS feed, which is
# linked from the podcast page.
#
# Copyright (C) 2026 Mario Babinec
# Released under GPLv2

use strict;
use warnings;
use utf8;

use Encode qw(decode_utf8);
use HTML::Entities qw(decode_entities);
use URI::Escape qw(uri_escape_utf8);

use Slim::Formats::XML;
use Slim::Networking::SimpleAsyncHTTP;
use Slim::Utils::Cache;
use Slim::Utils::Log;

use constant BASE        => 'https://podmaz.sk';
use constant PAGE_SIZE   => 25;      # podcasts per page on Podmaz
use constant LIST_TTL    => 3600;
use constant PODCAST_TTL => 6 * 3600;
use constant FEED_TTL    => 900;     # keep it short so new episodes show up soon
use constant UA          => 'Mozilla/5.0 (X11; Linux) Lyrion Podmaz plugin';

my $log   = logger('plugin.podmaz');
my $cache = Slim::Utils::Cache->new();

# ------------------------------------------------------------------ HTTP

sub _getHtml {
	my ($path, $ttl, $cb) = @_;
	my $url = $path =~ /^https?:/ ? $path : BASE . $path;

	# Cache the raw bytes: Slim::Utils::Cache does not keep the UTF-8 flag of a string
	if (defined(my $cached = $cache->get("podmaz:$url"))) {
		return $cb->(decode_utf8($cached));
	}

	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $bytes = shift->content // '';
			$cache->set("podmaz:$url", $bytes, $ttl) if length $bytes;
			$cb->(decode_utf8($bytes));
		},
		sub {
			my ($http, $error) = @_;
			$log->error("Failed to fetch $url: $error");
			$cb->(undef);
		},
		{ timeout => 20 },
	)->get($url, 'User-Agent' => UA, 'Accept-Language' => 'sk');
}

sub _text {
	my $s = shift // '';
	$s =~ s/<[^>]+>/ /g;
	$s = decode_entities($s);
	$s =~ s/\s+/ /g;
	$s =~ s/^ | $//g;
	return $s;
}

# ------------------------------------------------------------------ lists

# Podcasts on one list page (lib-box cards) and the number of the last page.
sub _parseList {
	my $html = shift;
	my @podcasts;

	# Only podcast cards - search results also contain episode and author sections
	while ($html =~ m{<a href="https://podmaz\.sk/podcast/([^"/?#]+)"[^>]*>\s*<div class="lib-box__top">(.*?)<h2 class="lib-box__name">(.*?)</h2>}gs) {
		my ($slug, $top, $name) = ($1, $2, $3);
		my ($img) = $top =~ /<img[^>]+src="([^"]+)"/;
		# Resized CDN images are always AVIF, which LMS cannot decode; the original
		# upload is often a JPEG (see also Plugin::_cover)
		$img =~ s/\?.*$// if $img;
		push @podcasts, { slug => $slug, title => _text($name), image => $img };
	}

	my $last = 1;
	while ($html =~ /[?&](?:amp;)?page=(\d+)/g) { $last = $1 if $1 > $last }

	return (\@podcasts, $last);
}

# A chunk of list $path (e.g. /top-podcasty, /kategoria/biznis): $count pages
# starting at $firstPage, fetched in parallel. Calls $cb->(\@podcasts, $lastPage),
# or $cb->(undef) on failure. Whole lists cannot be fetched at once - the most
# listened list alone has over 300 pages.
sub chunk {
	my ($class, $path, $firstPage, $count, $cb) = @_;

	my $sep = $path =~ /\?/ ? '&' : '?';
	my @pages = ($firstPage .. $firstPage + $count - 1);
	my (%result, $lastPage, $failed);
	my $pending = @pages;

	for my $page (@pages) {
		_getHtml("$path${sep}page=$page", LIST_TTL, sub {
			my $html = shift;
			if (defined $html) {
				my ($podcasts, $last) = _parseList($html);
				$result{$page} = $podcasts;
				$lastPage = $last if !$lastPage || $last > $lastPage;
			}
			else {
				$failed++;
			}
			return if --$pending;

			return $cb->(undef) if ($failed || 0) == @pages;
			# Pages past the end of the list just come back empty
			$cb->([ map { @{ $result{$_} || [] } } @pages ], $lastPage || 1);
		});
	}
}

sub searchPath {
	my ($class, $query) = @_;
	return '/vyhladavanie?s=' . uri_escape_utf8($query) . '&type=podcasts&zobrazenie=box';
}

# Category tree: [{ title, path, image, subs => [{ title, path, image }] }]
sub categories {
	my ($class, $cb) = @_;

	_getHtml('/kategorie', LIST_TTL * 24, sub {
		my $html = shift // return $cb->(undef);
		my @cats;

		for my $section (split /<div class="lib-sec__cats-section">/, $html) {
			my ($path, $title) = $section =~ m{<a href="https://podmaz\.sk(/kategoria/[^"]+)" class="lib-sec__cats-title[^"]*">([^<]+)</a>} or next;
			my @subs;
			while ($section =~ m{<a href="https://podmaz\.sk(/kategoria/[^"]+)" class="lib-sec__cat lib-cat [^"]*"><h2 class="lib-cat__name">([^<]+)</h2><img src="([^"]+)"}g) {
				push @subs, { path => $1, title => _text($2), image => $3 };
			}
			push @cats, { path => $path, title => _text($title), image => @subs ? $subs[0]{image} : undef, subs => \@subs };
		}

		$cb->(@cats ? \@cats : undef);
	});
}

# ------------------------------------------------------------------ podcast

# Podcast details: { slug, title, image, description, author, rss, count }
sub podcast {
	my ($class, $slug, $cb) = @_;

	_getHtml('/podcast/' . $slug, PODCAST_TTL, sub {
		my $html = shift // return $cb->(undef);

		my ($title)  = $html =~ m{<h1 class="lib-podcast__name">(.*?)</h1>}s;
		my ($image)  = $html =~ m{<img src="([^"]+)"[^>]*class="lib-podcast__artwork"};
		my ($desc)   = $html =~ m{<div class="lib-podcast__desc">(.*?)</div>}s;
		my ($author) = $html =~ m{<div class="lib-podcast__author">.*?<a [^>]*>(.*?)</a>}s;
		my ($rss)    = $html =~ m{class="lega-copy">\s*Podcast <a href="([^"]+)"};
		my ($count)  = $html =~ m{lib-podcast__count">\((\d+)};

		return $cb->(undef) unless $title;
		$cb->({
			slug        => $slug,
			title       => _text($title),
			image       => $image ? ($image =~ s/\?.*$//r) : undef,
			description => _text($desc),
			author      => _text($author),
			rss         => $rss ? decode_entities($rss) : undef,
			count       => $count,
		});
	});
}

# Episodes from the RSS feed (parsed by LMS itself, including itunes:duration/image).
sub episodes {
	my ($class, $rss, $cb) = @_;

	Slim::Formats::XML->getFeedAsync(
		sub { $cb->(shift) },
		sub {
			my ($error) = @_;
			$log->error("Failed to read RSS feed $rss: $error");
			$cb->(undef);
		},
		{ url => $rss, expires => FEED_TTL, timeout => 30 },
	);
}

1;
