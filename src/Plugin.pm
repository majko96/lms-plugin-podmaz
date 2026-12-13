package Plugins::Podmaz::Plugin;

# Podmaz - Slovak and Czech podcasts from podmaz.sk for Lyrion Music Server.
#
# Copyright (C) 2026 Mario Babinec
# Released under GPLv2

use strict;
use warnings;
use utf8;

use base qw(Slim::Plugin::OPMLBased);

use Date::Parse qw(str2time);
use List::Util qw(min);

use Slim::Utils::Cache;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(cstring);

use Plugins::Podmaz::API;

use constant ICON           => 'plugins/Podmaz/html/images/icon_svg.png';
use constant CHUNK_PAGES    => 4;      # 4 pages of 25 = 100 podcasts per level
use constant LATEST_MAX     => 100;    # episodes shown in "New episodes"
use constant LATEST_PER_POD => 20;     # newest episodes taken from each subscription
use constant COVER_TTL      => 30 * 86400;
use constant EPISODE_CHUNK  => 100;    # episodes per level of a podcast

my $cache = Slim::Utils::Cache->new();

my $prefs = preferences('plugin.podmaz');

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.podmaz',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_PODMAZ',
});

sub initPlugin {
	my $class = shift;

	$prefs->init({ subscriptions => [] });

	$class->SUPER::initPlugin(
		feed   => \&toplevel,
		tag    => 'podmaz',
		menu   => 'radios',
		is_app => 1,
		weight => 20,
	);

	# Context ("more") menu of a podcast in any list: add to / remove from favourites.
	# One word per verb: XMLBrowser only accepts single-verb queries.
	Slim::Control::Request::addDispatch(
		['podmazfavourite', 'items', '_index', '_quantity'],
		[0, 1, 1, \&_cliFavouriteMenu]
	);
	Slim::Control::Request::addDispatch(
		['podmazfavourite', 'toggle'],
		[0, 0, 1, \&_cliFavouriteToggle]
	);
}

sub getDisplayName { 'PLUGIN_PODMAZ' }

# ------------------------------------------------------------------ menu

sub toplevel {
	my ($client, $cb) = @_;

	my $list = sub {
		my ($key, $path) = @_;
		return {
			name        => cstring($client, $key),
			type        => 'link',
			url         => \&listHandler,
			passthrough => [{ path => $path }],
			image       => ICON,
		};
	};

	$cb->({ items => [
		{
			name  => cstring($client, 'PLUGIN_PODMAZ_SEARCH'),
			type  => 'search',
			url   => \&searchHandler,
			image => 'html/images/search.png',
		},
		{
			name  => cstring($client, 'PLUGIN_PODMAZ_SUBSCRIPTIONS'),
			type  => 'link',
			url   => \&subscriptionsHandler,
			image => ICON,
		},
		$list->('PLUGIN_PODMAZ_TOP', '/top-podcasty'),
		$list->('PLUGIN_PODMAZ_POPULAR', '/najpocuvanejsie-podcasty'),
		$list->('PLUGIN_PODMAZ_NEWEST', '/najnovsie-podcasty'),
		{
			name  => cstring($client, 'PLUGIN_PODMAZ_CATEGORIES'),
			type  => 'link',
			url   => \&categoriesHandler,
			image => ICON,
		},
	] });
}

# Podcast lists in chunks: CHUNK_PAGES Podmaz pages (100 podcasts) followed by a
# "More" item. Material requests whole lists at once, so real paging through
# index/quantity would mean downloading hundreds of pages.
sub listHandler {
	my ($client, $cb, $args, $pt) = @_;
	my $path  = $pt->{path};
	my $first = $pt->{page} || 1;

	Plugins::Podmaz::API->chunk($path, $first, CHUNK_PAGES, sub {
		my ($podcasts, $lastPage) = @_;
		return $cb->(_error($client)) unless $podcasts;
		return $cb->(_empty($client)) unless @$podcasts;

		my @items = map { _podcastItem($_) } @$podcasts;

		my $pageSize = Plugins::Podmaz::API::PAGE_SIZE;
		my $next     = $first + CHUNK_PAGES;
		if ($next <= $lastPage) {
			my $from = ($next - 1) * $pageSize + 1;
			my $to   = min($from + CHUNK_PAGES * $pageSize - 1, $lastPage * $pageSize);
			push @items, {
				name        => cstring($client, 'PLUGIN_PODMAZ_MORE', $from, $to, $lastPage * $pageSize),
				type        => 'link',
				url         => \&listHandler,
				passthrough => [{ path => $path, page => $next }],
				image       => ICON,
			};
		}

		$cb->({ items => \@items });
	});
}

sub searchHandler {
	my ($client, $cb, $args) = @_;
	my $query = $args->{search};
	return $cb->({ items => [] }) unless defined $query && length $query;

	listHandler($client, $cb, $args, { path => Plugins::Podmaz::API->searchPath($query) });
}

sub categoriesHandler {
	my ($client, $cb) = @_;

	Plugins::Podmaz::API->categories(sub {
		my $cats = shift or return $cb->(_error($client));

		$cb->({ items => [ map {
			my $cat = $_;
			{
				name  => $cat->{title},
				type  => 'link',
				image => $cat->{image} || ICON,
				items => [
					{
						name        => cstring($client, 'PLUGIN_PODMAZ_ALL_IN_CATEGORY'),
						type        => 'link',
						url         => \&listHandler,
						passthrough => [{ path => $cat->{path} }],
						image       => $cat->{image} || ICON,
					},
					map { {
						name        => $_->{title},
						type        => 'link',
						url         => \&listHandler,
						passthrough => [{ path => $_->{path} }],
						image       => $_->{image} || ICON,
					} } @{ $cat->{subs} },
				],
			}
		} @$cats ] });
	});
}

sub _podcastItem {
	my $p = shift;
	return {
		name        => $p->{title},
		type        => 'link',
		url         => \&podcastHandler,
		passthrough => [{ slug => $p->{slug} }],
		image       => _cover($p->{slug}) || $p->{image} || ICON,
		itemActions => {
			info => {
				command     => ['podmazfavourite', 'items'],
				fixedParams => { slug => $p->{slug} },
			},
		},
	};
}

# Podmaz serves many covers as AVIF (even with a .jpg name), which LMS cannot
# resize, so they would show up as a placeholder. Once a podcast has been opened
# we remember the cover from its RSS feed and prefer that one everywhere.
sub _cover {
	my $slug = shift;
	return $cache->get("podmaz:cover:$slug");
}

sub _rememberCover {
	my ($podcast, $feed) = @_;
	my $image = $feed && $feed->{image} or return;
	$cache->set("podmaz:cover:$podcast->{slug}", $image, COVER_TTL);
	$podcast->{image} = $image;
}

# ------------------------------------------------------------------ subscriptions

sub _subscriptions {
	my $subs = $prefs->get('subscriptions');
	return ref $subs eq 'ARRAY' ? @$subs : ();
}

sub _isSubscribed {
	my $slug = shift;
	return grep { $_->{slug} eq $slug } _subscriptions();
}

sub subscriptionsHandler {
	my ($client, $cb) = @_;

	my @subs = sort { lc $a->{title} cmp lc $b->{title} } _subscriptions();
	return $cb->(_text($client, 'PLUGIN_PODMAZ_NO_SUBSCRIPTIONS')) unless @subs;

	$cb->({ items => [
		{
			name  => cstring($client, 'PLUGIN_PODMAZ_LATEST_EPISODES'),
			type  => 'link',
			url   => \&latestHandler,
			image => ICON,
		},
		map { _podcastItem($_) } @subs,
	] });
}

# Newest episodes of all subscribed podcasts, merged and sorted by date.
sub latestHandler {
	my ($client, $cb) = @_;

	my @subs = _subscriptions();
	return $cb->(_text($client, 'PLUGIN_PODMAZ_NO_SUBSCRIPTIONS')) unless @subs;

	my @found;
	my $pending = @subs;
	my $done = sub {
		return if --$pending;
		my @sorted = sort { $b->{_time} <=> $a->{_time} } @found;
		splice @sorted, LATEST_MAX if @sorted > LATEST_MAX;
		return $cb->(_empty($client)) unless @sorted;
		$cb->({ items => [ map { $_->{item} } @sorted ] });
	};

	for my $sub (@subs) {
		Plugins::Podmaz::API->podcast($sub->{slug}, sub {
			my $podcast = shift;
			return $done->() unless $podcast && $podcast->{rss};
			$podcast = { %$podcast };

			Plugins::Podmaz::API->episodes($podcast->{rss}, sub {
				my $feed = shift;
				_rememberCover($podcast, $feed);
				my @items = $feed ? @{ $feed->{items} || [] } : ();
				splice @items, LATEST_PER_POD if @items > LATEST_PER_POD;

				for my $e (@items) {
					my ($item) = _episodeItem($e, $podcast, $feed) or next;
					push @found, { item => $item, _time => str2time($e->{pubdate} // '') || 0 };
				}
				$done->();
			});
		});
	}
}

# Toggle a podcast in the subscriptions. Returns a single text item, which
# Material shows as a message before refreshing the episode list (nextWindow).
sub toggleSubscription {
	my ($client, $cb, $args, $pt) = @_;
	my $podcast = $pt->{podcast};

	$cb->({ items => [{
		name        => _toggle($client, $podcast),
		type        => 'text',
		showBriefly => 1,
	}] });
}

# Adds the podcast to the favourites, or removes it. Returns the message to show.
sub _toggle {
	my ($client, $podcast) = @_;

	my @subs = _subscriptions();
	my $key;
	if (_isSubscribed($podcast->{slug})) {
		@subs = grep { $_->{slug} ne $podcast->{slug} } @subs;
		$key = 'PLUGIN_PODMAZ_UNSUBSCRIBED';
	}
	else {
		my $image = _cover($podcast->{slug}) || $podcast->{image};
		push @subs, { slug => $podcast->{slug}, title => $podcast->{title}, image => $image };
		$key = 'PLUGIN_PODMAZ_SUBSCRIBED';
	}
	$prefs->set('subscriptions', \@subs);

	return cstring($client, $key, $podcast->{title});
}

# podmazfavourite items <index> <quantity> slug:<slug>
# The context menu of a podcast item, with a single add/remove entry.
sub _cliFavouriteMenu {
	my $request = shift;
	my $client  = $request->client;
	my $slug    = $request->getParam('slug');

	unless ($slug) {
		$request->setStatusBadParams();
		return;
	}

	my $subscribed = _isSubscribed($slug);
	my @items = ({
		text       => cstring($client, $subscribed ? 'PLUGIN_PODMAZ_UNSUBSCRIBE' : 'PLUGIN_PODMAZ_SUBSCRIBE'),
		style      => 'itemNoAction',
		actions    => { go => { player => 0, cmd => ['podmazfavourite', 'toggle'], params => { slug => $slug } } },
		nextWindow => 'parent',
	});

	$request->addResult('offset', 0);
	$request->addResult('count', scalar @items);
	$request->addResult('item_loop', \@items);
	$request->setStatusDone();
}

# podmazfavourite toggle slug:<slug>
sub _cliFavouriteToggle {
	my $request = shift;
	my $client  = $request->client;
	my $slug    = $request->getParam('slug');

	unless ($slug) {
		$request->setStatusBadParams();
		return;
	}

	# Removing needs nothing else; adding needs the podcast's title and cover
	if (my ($sub) = grep { $_->{slug} eq $slug } _subscriptions()) {
		_toggle($client, $sub);
		return $request->setStatusDone();
	}

	$request->setStatusProcessing();
	Plugins::Podmaz::API->podcast($slug, sub {
		my $podcast = shift;
		_toggle($client, $podcast) if $podcast;
		$request->setStatusDone();
	});
}

# ------------------------------------------------------------------ episodes

# Episodes in chunks of EPISODE_CHUNK, followed by an "Older episodes" item.
# Material requests whole lists at once, so a feed with thousands of episodes
# would otherwise be sent in one go. The feed itself is cached (FEED_TTL), so
# opening the next chunk doesn't download it again.
sub podcastHandler {
	my ($client, $cb, $args, $pt) = @_;
	my $offset = $pt->{offset} || 0;

	Plugins::Podmaz::API->podcast($pt->{slug}, sub {
		my $podcast = shift or return $cb->(_error($client));
		$podcast = { %$podcast };    # don't modify the cached copy

		my $text = sub { $cb->({ items => [{ name => cstring($client, shift), type => 'text' }] }) };

		return $text->('PLUGIN_PODMAZ_NO_RSS') unless $podcast->{rss};

		Plugins::Podmaz::API->episodes($podcast->{rss}, sub {
			my $feed = shift or return $text->('PLUGIN_PODMAZ_ERROR');
			_rememberCover($podcast, $feed);

			my @all   = grep { $_->{enclosure} && $_->{enclosure}{url} } @{ $feed->{items} || [] };
			my $total = @all;
			my $last  = min($offset + EPISODE_CHUNK, $total) - 1;
			my @items = map { _episodeItem($_, $podcast, $feed) } @all[ $offset .. $last ];

			# The add/remove item belongs to the first chunk only
			unless ($offset) {
				my $subscribed = _isSubscribed($podcast->{slug});
				unshift @items, {
					name        => cstring($client, $subscribed ? 'PLUGIN_PODMAZ_UNSUBSCRIBE' : 'PLUGIN_PODMAZ_SUBSCRIBE'),
					type        => 'link',
					url         => \&toggleSubscription,
					passthrough => [{ podcast => $podcast }],
					nextWindow  => 'refresh',
					image       => ICON,
				};
				push @items, { name => cstring($client, 'PLUGIN_PODMAZ_EMPTY'), type => 'text' } unless $total;
			}

			my $next = $offset + EPISODE_CHUNK;
			if ($next < $total) {
				push @items, {
					name        => cstring($client, 'PLUGIN_PODMAZ_OLDER', $next + 1, min($next + EPISODE_CHUNK, $total), $total),
					type        => 'link',
					url         => \&podcastHandler,
					passthrough => [{ slug => $podcast->{slug}, offset => $next }],
					image       => ICON,
				};
			}

			$cb->({ items => \@items });
		});
	});
}

sub _episodeItem {
	my ($e, $podcast, $feed) = @_;
	my $url = $e->{enclosure} && $e->{enclosure}{url} or return ();

	my $duration = _seconds($e->{duration});
	my @info = grep { $_ } (_date($e->{pubdate}), _length($duration));

	return {
		name        => $e->{title},
		line1       => $e->{title},
		line2       => join(' · ', $podcast->{title}, @info),
		type        => 'audio',
		url         => $url,
		play        => $url,
		on_select   => 'play',
		image       => $e->{image} || ($feed && $feed->{image}) || $podcast->{image} || ICON,
		duration    => $duration,
		artist      => $podcast->{author} || $podcast->{title},
		album       => $podcast->{title},
		description => $e->{description},
	};
}

# ------------------------------------------------------------------ helpers

sub _error { _text(shift, 'PLUGIN_PODMAZ_ERROR') }
sub _empty { _text(shift, 'PLUGIN_PODMAZ_EMPTY') }

sub _text {
	my ($client, $key) = @_;
	return { items => [{ name => cstring($client, $key), type => 'text' }] };
}

# itunes:duration is either seconds or [h:]mm:ss
sub _seconds {
	my $d = shift // return;
	return $d if $d =~ /^\d+$/;
	my @p = reverse split /:/, $d;
	return unless @p && !grep { !/^\d+$/ } @p;
	return ($p[0] || 0) + 60 * ($p[1] || 0) + 3600 * ($p[2] || 0);
}

sub _date {
	my $t = str2time(shift // return) or return;
	my @l = localtime $t;
	return sprintf('%d. %d. %d', $l[3], $l[4] + 1, $l[5] + 1900);
}

sub _length {
	my $s = shift or return;
	my $min = int($s / 60 + 0.5);
	return $min >= 60 ? sprintf('%d h %d min', int($min / 60), $min % 60) : "$min min";
}

1;
