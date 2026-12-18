package Bliptown;
use Mojo::Base 'Mojolicious';
use Mojo::File qw(path);
use Mojo::Util qw(url_unescape generate_secret encode);
use Mojo::SQLite;
use Mojo::UserAgent;
use Mojo::Template;
use IO::Pipe;
use lib '.';
use POSIX qw(strftime);

use Geo::Location::IP::Database::SimpleReader;

use Bliptown::Model::User;
use Bliptown::Model::File;
use Bliptown::Model::Page;
use Bliptown::Model::Metadata;
use Bliptown::Model::Mustache;
use Bliptown::Model::DNS;
use Bliptown::Model::CustomerPortal;
use Bliptown::Model::Subscription;
use Bliptown::Model::Webhook;
use Bliptown::Model::IPC;
use Bliptown::Model::Email;
use Bliptown::Model::Token;
use Bliptown::Model::Util;

sub startup {
	my $app = shift;

	my $health_file = path($ENV{BLIPTOWN_HEALTH_FILE})->remove->touch;
	$app->log->debug("Creating worker health file '$health_file'");

	$app->config(
		app_log_priority => {
			trace	=> 'local1.debug',
			debug	=> 'local1.debug',
			info	=> 'local1.info',
			warn	=> 'local1.warning',
			error	=> 'local1.err',
			fatal	=> 'local1.crit',
		},
		visitor_log_priority => 'local2.info',
		render_exts => [ qw(md html css txt js) ],
		cdn_exts => {
			eot		=> 1,
			ttf		=> 1,
			woff	=> 1,
			woff2	=> 1,
			jpg		=> 1,
			jpeg	=> 1,
			png		=> 1,
			webp	=> 1,
			gif		=> 1,
			mp3		=> 1,
			mp4		=> 1,
			mpeg	=> 1,
			webm	=> 1,
			pdf		=> 1,
		},
		prettydate_fmts => {
			euro		=> '%e %B %Y',
			us			=> '%B %e, %Y',
			monthyear	=> '%B %Y',
			year		=> '%Y',
			iso			=> '%F',
		},
		csp_default =>
		  q{ default-src 'self'; }
		. q{ object-src 'none'; }
		. q{ base-uri 'none'; }
		. q{ frame-ancestors 'none'; }
		. q{ form-action 'self'; }
		. q{ img-src 'self'; }
		. q{ style-src 'self'; }
		. q{ script-src 'self'; }
		. q{ connect-src 'self'; },
		csp_pages =>
		  q{ default-src 'self'; }
		. q{ object-src 'none'; }
		. q{ base-uri 'none'; }
		. q{ frame-ancestors blip.town staging-blip.town; }
		. q{ img-src 'self' https:; }
		. q{ font-src 'self' https:; }
		. q{ style-src 'self' 'unsafe-inline' https:; }
		. q{ script-src 'self'; }
		. q{ frame-src 'self' https:; }
		. q{ connect-src 'self'; },
		csp_paddle =>
		  q{ default-src 'self'; }
		. q{ object-src 'none'; }
		. q{ base-uri 'none'; }
		. q{ frame-ancestors 'none'; }
		. q{ form-action 'self'; }
		. q{ img-src 'self'; }
		. q{ frame-src 'self' https://sandbox-buy.paddle.com https://buy.paddle.com; }
		. q{ style-src 'self' 'unsafe-inline' https://sandbox-cdn.paddle.com https://cdn.paddle.com; }
		. q{ script-src 'self' 'unsafe-inline' https://sandbox-cdn.paddle.com https://cdn.paddle.com; }
		. q{ connect-src 'self' https://paddle.com; },
	);

	if ($app->mode eq 'production') {
		my %log_pipe;
		$app->log->handle(undef);
		$app->log->format(sub {
			my ($time, $level, @lines) = @_;
			return "[$$] [$level] @lines\n";
		});
		$app->log->on(
			message => sub {
				my ($log, $level, @lines) = @_;
				my $pipe = $log_pipe{$level} //= do {
					my $logger = IO::Pipe->new;
					$logger->writer('/usr/bin/logger', '-t', 'bliptown', '-p', $app->config->{app_log_priority}->{$level});
					$logger->autoflush(1);
					$logger;
				};
				$pipe->print(encode('UTF-8', $log->format->(time, $level, @lines)))
					or undef $log_pipe{$level};
			}
		);
	}

	$app->secrets([
		$ENV{BLIPTOWN_SECRET_OLD},
		$ENV{BLIPTOWN_SECRET_NEW},
	]);

	my $cookie_name = $app->mode eq 'production' ? '__Host-bliptown' : 'bliptown';
	$app->sessions->cookie_name($cookie_name);
	$app->sessions->secure(1) if $app->mode eq 'production';
	$app->sessions->encrypted(1);

	$app->max_request_size(1024 * 1024 * 250);

	delete $app->static->extra->{'favicon.ico'};

	$app->hook(
		after_dispatch => sub {
			my $c = shift;
			return unless $app->mode eq 'production';
			return unless $c->res->code && $c->res->code == 500;

			my %data = (
				content => $c->stash('exception') // '500 internal server error',
				method => $c->req->method,
				url => $c->req->url->to_abs,
				date => strftime("%a, %d %b %Y %H:%M:%S %z", localtime),
				host => $ENV{BLIPTOWN_DOMAIN},
				id => substr(generate_secret, 0, 32),
			);

			my $template = Mojo::Template->new(vars => 1);
			my $content = $template->render(<<'EOF', \%data);
From: Bliptown Mayor <support@blip.town>
To: Bliptown Mayor <support@blip.town>
Date: <%= $date %>
Message-ID: <%= $id %>@<%= $host %>
Subject: Internal Server Error

We regret to inform you that Bliptown has suffered an internal server
error. Here are the details:

<%= $method %> <%= $url %>

<%= $content %>
EOF

			my $email = Bliptown::Model::Email->new;
			$email->send_email({
				recipient => 'support@blip.town',
				content => $content,
			})
		}
	);

	$app->helper(
		sqlite => sub {
			my $db = path($ENV{BLIPTOWN_DB});
			state $sql = Mojo::SQLite->new("sqlite:$db");
			return $sql;
		}
	);

	my $migrations_path = $app->home->child('migrations.sql');
	$app->sqlite->migrations->from_file($migrations_path)->migrate($ENV{BLIPTOWN_DB_SCHEMA});

	$app->helper(
		db => sub {
			my $c = shift;
			state $db = $c->sqlite->db;
			$db->query("PRAGMA busy_timeout = 10000");
			return $db;
		}
	);

	my $schema = $app->db->select('mojo_migrations', 'version')->array->[0];
	$app->log->debug("Database schema: $schema");

	$app->helper(
		geoip => sub {
			my $db = path($ENV{BLIPTOWN_GEOIP_DB});
			state $reader = Geo::Location::IP::Database::SimpleReader->new(
				file => $db,
				locales => ['en']
			);
			return $reader;
		}
	);

	$app->helper(
		ipc => sub {
			state $ipc = Bliptown::Model::IPC->new;
			return $ipc;
		}
	);

	$app->helper(
		customer_portal => sub {
			my $c = shift;
			return Bliptown::Model::CustomerPortal->new(
				util => $c->util,
			);
		}
	);

	$app->helper(
		subscription => sub {
			my $c = shift;
			return Bliptown::Model::Subscription->new(
				db => $c->db,
			);
		}
	);

	$app->helper(
		webhook => sub {
			return Bliptown::Model::Webhook->new;
		}
	);


	$app->helper(
		user => sub {
			my $c = shift;
			return Bliptown::Model::User->new(
				db => $c->db,
			);
		}
	);

	$app->helper(
		page => sub {
			my $c = shift;
			return Bliptown::Model::Page->new(
				user => $c->user,
				metadata => $c->metadata,
				mustache => $c->mustache,
				util => $c->util
			);
		}
	);

	$app->helper(
		metadata => sub {
			return Bliptown::Model::Metadata->new;
		}
	);

	$app->helper(
		mustache => sub {
			my $c = shift;
			my $fmt = $c->get_user_prettydate_fmt($c->get_req_username);
			return Bliptown::Model::Mustache->new(
				user => $c->user,
				metadata => $c->metadata,
				util => $c->util,
				prettydate_fmt => $fmt,
			);
		}
	);

	$app->helper(
		file => sub {
			return Bliptown::Model::File->new;
		}
	);

	$app->helper(
		token => sub {
			my $c = shift;
			return Bliptown::Model::Token->new(
				db => $c->db
			);
		}
	);

	$app->helper(
		email => sub {
			my $c = shift;
			return Bliptown::Model::Email->new(
				user => $c->user,
				token => $c->token,
				util => $c->util,
			);
		}
	);

	$app->helper(
		dns => sub {
			my $c = shift;
			return Bliptown::Model::DNS->new(
				util => $c->util,
			);
		}
	);

	$app->helper(
		util => sub {
			my $c = shift;
			my $user_path = $c->get_req_user_path;
			return Bliptown::Model::Util->new(
				user_path => $user_path,
			);
		}
	);

	$app->helper(
		get_user_rec => sub {
			my $c = shift;
			my $username = $c->session('username') or return;
			my $user_rec = $c->stash('user_rec')
				|| $c->user->read_user({ key => 'username', username => $username });
			$c->stash(user_rec => $user_rec);
			return $user_rec;
		}
	);

	$app->helper(
		get_user_path => sub {
			my ($c, $username) = @_;
			return unless $username;
			my $path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username);
			return unless -d $path;
			return $path->realpath;
		}
	);

	$app->helper(
		get_req_user_path => sub {
			my $c = shift;
			my $path = $c->stash('req_user_path');
			unless ($path) {
				my $host = $c->req->url->to_abs->host or return;
				if ($host =~ /(?:^|\.)\Q$ENV{BLIPTOWN_DOMAIN}\E$/ || $host eq 'localhost') {
					my @host_parts = split(/\./, $host);
					my $username = @host_parts >= 3 ? $host_parts[-3] : 'mayor';
					$path = $c->get_user_path($username) or return;
				}
				else {
					$path = path($ENV{BLIPTOWN_DATA_HOME}, 'domains', $host);
					return unless -l $path;
					$path = $path->realpath or return;
				}
				$c->stash(req_user_path => $path);
			};
			return $path;
		}
	);

	$app->helper(
		get_req_username => sub {
			my $c = shift;
			my $req_username = $c->stash('req_username');
			unless ($req_username) {
				my $path = $c->get_req_user_path or return;
				$req_username = ${$path->to_array}[-1];
				$c->stash(req_username => $req_username);
			}
			return $req_username;
		}
	);

	$app->helper(
		get_user_custom_domains => sub {
			my ($c, $username) = @_;
			my $path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username, '_domains.txt');
			return unless -f $path;
			my $domain_re = qr/^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/;
			my @domains = grep { $_ =~ $domain_re } split(/\n/, $path->slurp);

			my @valid_domains;
			foreach my $domain (@domains) {
				my $domain_path = path($ENV{BLIPTOWN_DATA_HOME}, 'domains', $domain);
				next unless -l $domain_path;
				my $domain_realpath = eval { $domain_path->realpath };
				next unless -d $domain_realpath;
				my $owner = ${$domain_realpath}[-1];
				next unless $owner eq $username;
				push @valid_domains, $domain;
			}

			return @valid_domains;
		}
	);

	$app->helper(
		get_user_prettydate_fmt => sub {
			my ($c, $username) = @_;
			my $path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username, '_prettydate.txt');
			my $style = -f $path ? $c->util->read_file_line($path) : 'euro';
			my $fmt = $c->app->config->{prettydate_fmts}->{$style};
			return $fmt;
		}
	);

	$app->helper(
		get_file => sub {
			my ($c, $slug) = @_;
			my $user_path = $c->get_req_user_path or return;
			my $path = path($user_path, $slug);
			if (-f $path && -r $path) {
				return unless index($path, $user_path) == 0;
				return $path;
			}

			foreach my $ext (@{$c->app->config->{render_exts}}) {
				my $path_ext = path("$path.$ext");
				if (-f $path_ext && -r $path_ext) {
					next unless index($path_ext, $user_path) == 0;
					return $path_ext;
				}

			foreach my $ext ('html', 'md') {
					my $path_index = path($path, "index.$ext");
					if (-f $path_index && -r $path_index) {
						next unless index($path_index, $user_path) == 0;
						return $path_index;
					}
				}
			}
			return;
		}
	);

	my $visitor_log;

	$app->helper(
		visitor_log => sub {
			$visitor_log //= do {
				my $logger = IO::Pipe->new;
				$logger->writer('/usr/bin/logger', '-t', 'bliptown-visitor', '-p', $app->config->{visitor_log_priority});
				$logger->autoflush(1);
				Mojo::Log->new(
					level => 'info',
					handle => $logger,
					format => sub {
						my ($time, $level, @lines) = @_;
						return join("\t", int($time), @lines) . "\n";
					},
				);
			};
		}
	);

	my $ua = Mojo::UserAgent->new;
	my $url = $app->util->create_paddle_url('/settings/checkout-styles-overlay');
	my $key = $ENV{BLIPTOWN_PADDLE_API_KEY};
	$ua->patch($url, { 'Authorization' => "Bearer $key" }, json => {
		primary_checkout_color => $ENV{BLIPTOWN_PADDLE_CHECKOUT_COLOR} || '#000000'
	});

	$app->defaults(
		csp => $app->config->{csp_default},
		paddle => undef,
		site_title => 'Bliptown',
		page_title => 'Untitled',
		description => 'A very talented artist',
		author => 'Anonymous',
		scripts => [],
		username => '',
		customize => undef,
		editable => undef,
		header => '',
		menu => '',
		footer => '',
		content => '',
		ext => 'md',
		redirect => '/',
		includes => [],
		theme => '',
	);

	$app->hook(
		before_server_start => sub {
			my $server = shift;
			$server->on(
				heartbeat => sub {
					my $prefork = shift;
					path($ENV{BLIPTOWN_HEALTH_FILE})->spew($prefork->healthy);
				}
			);
		}
	);

	$app->hook(
		before_dispatch => sub {
			my $c = shift;
			my $req_url = $c->req->url->to_abs;

			if ((url_unescape $req_url) =~ /[\x00-\x1F\x7F]/) {
				$c->render(
					status => 400,
					format => 'txt',
					text => '400 Bad Request: malformed URL characters.'
				);
				return;
			}

			my $host = $req_url->host or return;
			return if $host =~ /(?:^|\.)\Q$ENV{BLIPTOWN_DOMAIN}\E$/;
			return if $host eq 'localhost';

			my $username = $c->get_req_username or return;

			my @custom_domains = $c->get_user_custom_domains($username);
			return unless grep { $_ eq $host } @custom_domains;
			return if $host eq $custom_domains[0];
			my $url = $req_url->host($custom_domains[0]);
			$c->redirect_to($url);
			return;
		}
	);

	$app->hook(
		before_routes => sub {
			my $c = shift;
			my $req_url = $c->req->url->to_abs;
			my $host = $req_url->host or return;

			if ($host eq "cdn-origin.$ENV{BLIPTOWN_DOMAIN}") {
				my $req_username = shift @{$req_url->path->parts} or return;
				my $slug = join '/', @{$req_url->path->parts};
				my $path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $req_username, $slug);
				if (-f $path) {
					my $max_age = 365 * 24 * 60 * 60;
					$c->res->headers->cache_control("public, must-revalidate, max-age=$max_age");
					return $c->reply->file($path);
				}
			}
			elsif ($c->app->mode eq 'production' && $c->session('username') && $c->session('username') eq $c->get_req_username) {
				$c->res->headers->cache_control('no-cache');
			}
			elsif ($c->app->mode eq 'production') {
				$c->res->headers->cache_control('public, max-age=60, stale-while-revalidate=600');
				$c->res->headers->vary('Cookie');
			}
			return;
		}
	);

	$app->hook(
		after_dispatch => sub {
			my $c = shift;
			$c->res->headers->content_security_policy($c->stash('csp'));
			$c->res->headers->header('Permissions-Policy' => 'payment=(https://buy.paddle.com)');
			return;
		}
	);

	my $r = $app->routes;

	$r->post('/_webhooks/:hook')->to(controller => 'Webhooks', action => 'handle_webhook')->name('handle_webhook');

	$r->post('/_join')->to(controller => 'Users', action => 'user_join')->name('user_join');
	$r->post('/_login')->to(controller => 'Users', action => 'generate_login')->name('generate_login');
	$r->post('/_logout')->to(controller => 'Users', action => 'generate_logout')->name('generate_logout');
	$r->get('/_logout')->to(controller => 'Users', action => 'user_logout')->name('user_logout');
	$r->get('/_auth')->to(controller => 'Users', action => 'user_auth')->name('user_auth');

	$r->post('/_track')->to(controller => 'Analytics', action => 'track_visit')->name('track_visit');

	$r->get('/_mysite' => sub {
		my $c = shift;
		my $username = $c->session('username');

		unless ($username) {
			$c->flash(info => 'Login required');
			return $c->redirect_to('/');
		}

		my @custom_domains = $c->get_user_custom_domains($username);
		my $host = @custom_domains ? $custom_domains[0] : "$username.$ENV{BLIPTOWN_DOMAIN}";
		my $url = $c->util->create_bliptown_url({
			host => $host,
		});

		return $c->redirect_to($url);
	})->name('my_site');

	my $protected = $r->under(sub {
		my $c = shift;
		my $username = $c->session('username');
		my $req_username = $c->get_req_username;
		return $c->reply->not_found unless $req_username;
		if ($c->req->method ne 'GET') {
			my $v = $c->validation;
			if ($v->csrf_protect->has_error('csrf_token')) {
				$c->render(
					status => 403,
					format => 'txt',
					text => '403 Forbidden: bad or missing CSRF token.'
				);
				return;
			}
		}

		if ($username && $username eq $req_username) {
			my $route_name = $c->match->endpoint->name;
			unless ($route_name && ($route_name eq 'list_settings' || $route_name eq 'save_settings')) {
				my $status = $c->get_user_rec->{status};
				my $scheduled_change = $c->get_user_rec->{scheduled_change_at};
				unless ($status && $status eq 'active') {
					$c->flash(info => 'Please subscribe first');
					return $c->redirect_to('list_settings');
				}
			}
			return 1;
		}
		else {
			$c->render(
				status => 403,
				format => 'txt',
				text => '403 Forbidden: sorry, this page requires a login.'
			);
			return;
		}
	});

	my $private = $protected->under(sub {
		my $c = shift;
		$c->stash(prefix => 'private');
		return 1;
	});

	my $block_demo = sub {
		my $c = shift;
		my $username = $c->session('username') // '';
		if ($username eq 'demo') {
			$c->render(
				status => 403,
				format => 'txt',
				text => '403 Forbidden: demo user cannot perform this action.'
			);
			return;
		}
		return 1;
	};

	$private->get('/_raw/private/*catchall')->to(controller => 'Pages', action => 'render_raw', catchall => '')->name('render_private_raw');
	$private->get('/private/*catchall')->to(controller => 'Pages', action => 'render_page', catchall => '')->name('render_private_page');

	$protected->post('/_edit')->to(controller => 'Pages', action => 'save_page')->name('save_page');
	$protected->get('/_new/*catchall')->to(controller => 'Pages', action => 'new_page', catchall => '')->name('new_page');
	$protected->get('/_edit/*catchall')->to(controller => 'Pages', action => 'edit_page', catchall => '')->name('edit_page');

	$protected->post('/_new_redirect')->to(controller => 'Files', action => 'link_files')->name('link_files');
	$protected->post('/_new_directory')->to(controller => 'Files', action => 'new_directory')->name('new_directory');
	$protected->post('/_new')->to(controller => 'Files', action => 'new_file')->name('new_file');
	$protected->post('/_delete_match')->to(controller => 'Files', action => 'delete_matching_files')->name('delete_matching_files');
	$protected->post('/_delete')->to(controller => 'Files', action => 'delete_file')->name('delete_file');
	$protected->post('/_rename_match')->to(controller => 'Files', action => 'rename_matching_files')->name('rename_matching_files');
	$protected->post('/_rename')->to(controller => 'Files', action => 'rename_file')->name('rename_file');
	$protected->post('/_download_site')->to(controller => 'Files', action => 'download_site')->name('download_site');
	$protected->under($block_demo)->post('/_upload')->to(controller => 'Files', action => 'upload_files')->name('upload_files');
	$protected->post('/_restore')->to(controller => 'Files', action => 'restore_version', catchall => '')->name('restore_version');
	$protected->get('/_diff/*catchall')->to(controller => 'Files', action => 'render_diff')->name('render_diff');
	$protected->get('/_versions/*catchall')->to(controller => 'Files', action => 'list_versions', catchall => '')->name('list_versions');
	$protected->get('/_files/*catchall')->to(controller => 'Files', action => 'list_files', catchall => '')->name('list_files');

	$protected->under($block_demo)->post('/_settings')->to(controller => 'Settings', action => 'save_settings')->name('save_settings');
	$protected->under($block_demo)->post('/_delete_account')->to(controller => 'Users', action => 'delete_account')->name('delete_account');
	$protected->get('/_settings')->to(controller => 'Settings', action => 'list_settings')->name('list_settings');

	$protected->get('/_stats')->to(controller => 'Analytics', action => 'render_stats')->name('render_stats');

	$protected->under($block_demo)->get('/_paddle')->to(controller => 'Settings', action => 'new_customer_portal')->name('new_customer_portal');

	$r->post('/_forms/:form')->to(controller => 'Forms', action => 'submit_form')->name('submit_form');

	$r->get('/_theme/<:theme>.css')->to(controller => 'Pages', action => 'render_theme')->name('render_theme');

	$r->get('/_health')->to(controller => 'Health', action => 'health_check')->name('health_check');
	$protected->get('/_error' => sub {
		my $c = shift;
		$c->reply->exception('500 internal server error test: everything has gone wrong!');
		return;
	})->name('error_check');

	$r->get('/_raw/*catchall')->to(controller => 'Pages', action => 'render_raw', catchall => '')->name('render_raw');
	$r->get('/*catchall')->to(controller => 'Pages', action => 'render_page', catchall => '')->name('render_page');
}

return 1;

=head1 NAME

Bliptown - A portfolio platform for artists and creatives.

Bliptown is a flat-file CMS using the Perl Mojolicious web framework
and Markdown files. There is a small SQLite database for user
settings, login tokens and subscription details. The server runs
NetBSD and Bliptown is heavily integrated into the system.

=head1 DESCRIPTION

=head2 Commands

=over

=item * Install dependencies: C<carmel install>

=item * Run tests: C<carmel exec prove>

=item * Run a single test: C<carmel exec prove t/controller_files.t>

=item * Syntax check a file: C<carmel exec perl -w -c lib/Bliptown.pm>

=item * Run a development server: C<carmel exec morbo script/bliptown>

=item * On macOS, run the helper locally under launchd with
  F<etc/town.blip.helper.plist> in inetd compatibility mode

=item * Inspect the outgoing mail queue: F<bin/msmtp-listqueue.sh>

=item * Send outgoing mail: F<bin/msmtp-runqueue.sh>

=item * The deployed app starts with C<perl -Ilocal/lib/perl5/script/bliptown>

=item * Generate F<stats.json> per user from the shared visitor log
  F</var/log/bliptown/visitor.log>: F<bin/bliptown_analytics> (run hourly
  by F</etc/hourly.local>)

=back

=head2 Architecture

=over

=item * F<lib/Bliptown.pm> wires config, helpers, hooks, and routes.

=item * Controllers live in F<lib/Bliptown/Controller/>; models/helpers live
  in F<lib/Bliptown/Model/>.

=item * User content under C<BLIPTOWN_DATA_HOME/users/<username>>
  symlinked to user's home directory F<~/site>, while account state
  lives in SQLite via C<Mojo::SQLite>.

=item * Logging goes through syslogd. C<Mojo::Log> levels are
  dispatched per level to logger(1) (facility local1, exact-severity
  routes in F</etc/syslog.conf> give F<info.log> and F<error.log>);
  raw fd 1/2 output is caught by F<etc/rc.d/bliptown> as local0.notice
  into F<daemon.log>. The visitor log writes to facility local2 and
  gives F<visitor.log> which is consumed hourly by
  F<bin/bliptown_analytics>. F<bin/update-certs.sh> output is logged
  to facility local3 into F<domains.log>.

=item * Privileged filesystem operations are not done directly in
  controllers. They go through F<bin/bliptown_helper>, an inetd(8)
  service listening on 127.0.0.1:9000, over a TCP socket using JSON
  (C<Model::IPC>). Allowed commands: C<user_add>, C<user_delete>,
  C<write_blob>, C<update_file>, C<rename_files>, C<delete_files>,
  C<link_files>, C<make_directory>, C<git_log_file>,
  C<git_show_diff>, C<git_checkout_file>, C<download_site>.

=item * New accounts are provisioned lazily on first login:
  C<Controller::Users::user_auth> sends C<user_add> to the helper
  unless the user's site directory already exists. The helper
  C<user_add> creates the system user with C<useradd -m>, clones the
  bare skeleton repository F<repos/skel.git> into the user's site
  directory F<users/username> and bare repository
  F<repos/username.git>, resets the repository history to a fresh
  initial commit of the skeleton, writes a starter F<index.md>,
  and symlinks F<~/site> and F<~/site.git> to them.

=item * Markdown page rendering is handled by C<Model::Page>, which combines
  YAML frontmatter, Mustache-style templating, md4c rendering, and DOM
  post-processing.

=item * Routing is host-aware: C<get_req_username> maps subdomains/custom
  domains to a user, and the page/file helpers always resolve paths
  relative to C<BLIPTOWN_DATA_HOME/users>.

=item * Custom domains are verified in C<Model::DNS> that a
  C<_bliptown> TXT record matches the owning user.

=item * User login is passwordless: C<Controller::Users> and C<Model::Email>
  implement a magic-link flow (one-time tokens in SQLite, emailed as
  RFC 822 messages piped to C<$BLIPTOWN_SENDMAIL_PATH>).

=item * Outgoing mail has no local MTA: C<BLIPTOWN_SENDMAIL_PATH>
 points to a sendmail compatible binary, triggering
 F<bin/msmtp-enqueue.sh>, which spools messages in
 F</var/db/msmtp/queue> and hands them to msmtp through
 F<bin/msmtp-runqueue.sh> when the smarthost is reachable.
 F<etc/msmtprc> holds the smarthost account configuration and
 F</etc/msmtp.passwd> holds the password.

=item * Billing uses Paddle: C<Model::CustomerPortal> creates
  customer-portal sessions via the Paddle REST API with
  C<Mojo::UserAgent>, C<Model::Subscription> stores subscriptions in
  SQLite (including scheduled changes such as cancellation at period
  end), and C<Controller::Webhooks> handles C<customer.created>,
  C<customer.updated>, C<subscription.created>, and
  C<subscription.updated> events at C</_webhooks/:hook>, verifying the
  C<Paddle-Signature> HMAC with C<Model::Webhook>. The app patches the
  Paddle checkout color at startup, settings pages embed the Paddle
  overlay under C<csp_paddle>, and logged-in users without an active
  subscription are redirected to the settings page.

=item * Static assets are served through Bunny CDN (C<cdn.blip.town>):
  the C<cdn-origin.BLIPTOWN_DOMAIN> route serves user files for the
  CDN to pull, and file deletions purge the CDN through its API
  (C<Model::File>, C<BLIPTOWN_BUNNY_API_HOST>/C<BLIPTOWN_BUNNY_API_KEY>).

=item * F<etc/weekly.local> refreshes the Bunny CDN edge-server IP
  allowlists and the GeoLite2 country database.

=item * Nginx terminates TLS (uacme certificates), proxies to the
  Mojolicious prefork server on 127.0.0.1:8080, rate-limits per IP,
  and sends obvious probes (F<.php> requests, control characters) to
  F<bin/rate_limit>, an inetd(8) service on 127.0.0.1:9666 that adds
  the offender to the npf C<rate_limit> table; F<etc/hourly.local>
  expires entries after 24 hours.

=item * F<bin/npf-badhost> (run by F<etc/daily.local>) rebuilds
  F</etc/blocklist.txt> from public IP blocklists and loads it into
  the npf C<badhost> table.

=item * F<etc/blocklistd.conf> defines rules for C<blocklistd> to track
  and block brute-force SSH login attempts.

=item * Daily maintenance (F<etc/daily.local>): dump(8) backups to a
  remote storage box with checksum verification, SQLite C<.backup>
  snapshots to F</var/db/bliptown/backups> with 30-day retention,
  expired login-token cleanup, and database integrity check.

=item * TLS certificate renewal is handled by F<bin/update-certs.sh>,
  run from root's crontab every 10 minutes (C<*/10 * * * *>; its
  output is logged to syslog facility local3
  (F</var/log/bliptown/domains.log>). Each run checks with C<uacme>
  whether a certificate is due for renewal and only then issues a new
  one: the internal wildcard certificate uses the F<bin/nsupdate.sh>
  dns-01 hook, user custom-domain certificates use the
  F</usr/pkg/libexec/uacme/uacme.sh> http-01 hook. Before issuing, the
  domain's A record is verified to point at the server, and stale
  symlinks in C<BLIPTOWN_DATA_HOME/domains> whose owner no longer
  lists the domain in F<_domains.txt> are removed.

=item * Users also have SSH access to their site directory:
  F<bin/bliptown-dispatch.sh> as the forced command dispatches
  sftp/git-shell/rsync and drops other logins into F<bin/bliptown-shell>,
  a restricted interactive shell.

=item * Shared page themes are in the mayor's account:
  F<users/mayor/themes/THEME.css>, served by the C<_theme> route
  (C<Controller::Pages::render_theme>). A C<theme> URL query parameter
  (C<?theme=THEME>) makes the page layout load
  C</_theme/THEME.css> instead of the user's own F<style.css>.

=back

=head2 Conventions

=over

=item * Use the existing C<Mojo::Base> package style, keep modules ending
  with C<return 1;>, and prefer small controller actions that delegate
  work to models or IPC helpers.

=item * Keep file access constrained to the user root and reuse
  C<get_file> and C<ipc-E<gt>send_message> instead of open-coding
  path resolution or helper calls.

=item * Preserve the existing page syntax: C<---> YAML frontmatter,
  C<{{ }}> variables, C<{{ # ... }}> sections, and C<{{ E<gt> ... }}>
  partials.

=item * Preserve the current error flow: helper failures are surfaced
  with C<reply-E<gt>exception>, while user-facing validation issues use
  flash messages and redirects.

=item * C<demo> is treated as a restricted account for destructive
  actions.

=item * Tests use F<t/lib/BliptownTest.pm> to a initialize test
  environment.

=item * Tests avoid the real F<bliptown_helper> socket by swapping in
  F<t/lib/FakeIPC.pm> for the C<ipc> helper.

=item * Tests avoid production operations with F<t/lib/FakeDNS.pm> for
  DNS resolution, F<t/lib/FakeEmail.pm> for sending email, and
  F<t/lib/FakeVisitorLog.pm> for visitor logs.

=item * Prefer simple, pragmatic, clear, elegant code. Follow the I<12
  Factor App> methodology, except for "Twelve-factor apps also do not
  rely on the implicit existence of any system tools" as Bliptown is
  deeply integrated with NetBSD.

=back

=head2 Environment Variables

All runtime configuration comes from the environment, sourced from
F<$HOME/.envrc> by the service F<etc/rc.d/bliptown>. See F<.envrc.def>
for the full list.

=over

=item * C<BLIPTOWN_SECRET_OLD>, C<BLIPTOWN_SECRET_NEW>: application
  secrets for sessions and CSRF tokens; old first so rotated secrets
  keep validating existing cookies.

=item * C<BLIPTOWN_HEALTH_FILE>: file touched by the prefork heartbeat
  hook and read by the C<_health> route.

=item * C<BLIPTOWN_HELPER_HOST>, C<BLIPTOWN_HELPER_PORT>: TCP endpoint
  of the privileged helper (F<bin/bliptown_helper> via inetd).

=item * C<BLIPTOWN_DOMAIN>: the primary domain; used for subdomain to
  username mapping, custom-domain checks, CSP frame-ancestors, and
  outgoing email.

=item * C<BLIPTOWN_SCHEME>, C<BLIPTOWN_PORT>: scheme and optional port
  used when generating URLs (magic links, C<_mysite> redirect).

=item * C<BLIPTOWN_ENABLE_USER_JOIN>: enables the C<_join> route;
  without it C<Controller::Users::user_join> returns 404.

=item * C<BLIPTOWN_DATA_HOME>: root of all per-instance data:
  F<users/>, F<domains/>, F<repos/>, F<stats/>.

=item * C<BLIPTOWN_DB>, C<BLIPTOWN_DB_SCHEMA>: SQLite database path and
  migration version to migrate to (F<migrations.sql>).

=item * C<BLIPTOWN_GEOIP_DB>: GeoLite2 country database (F<.mmdb>) used
  by the C<geoip> helper for visitor stats.

=item * C<BLIPTOWN_MD4C_HTML_LIB>: paths to the md4c shared libraries
  used via FFI by C<Model::Page>.

=item * C<BLIPTOWN_SENDMAIL_PATH>: sendmail-compatible binary used to
  send outgoing mail; points at F</usr/sbin/sendmail>.

=item * C<BLIPTOWN_BUNNY_API_HOST>, C<BLIPTOWN_BUNNY_API_KEY>: Bunny
  CDN purge API endpoint and access key (C<Model::File>).

=item * C<BLIPTOWN_PADDLE_API_HOST>, C<BLIPTOWN_PADDLE_API_KEY>:
  Paddle REST API endpoint and key (C<Model::CustomerPortal>, checkout
  color patching at startup).

=item * C<BLIPTOWN_PADDLE_WEBHOOK_KEY>: shared secret for verifying
  C<Paddle-Signature> HMACs (C<Model::Webhook>).

=item * C<BLIPTOWN_PADDLE_PRICE_ID>: the subscription price passed to
  the subscribe button on the settings page (C<Controller::Settings>).

=item * C<BLIPTOWN_PADDLE_CHECKOUT_COLOR>: primary checkout color
  patched into the Paddle checkout at startup.

=back

=head2 System Installation

NetBSD installation:

  > vesa on
  > boot

Follow installation prompts.

Ensure boot without black screen:

  # cat <<EOF > /boot.cfg
  menu=Boot normally:rndseed /var/db/entropy-file; vesa on; boot
  menu=Boot single user:rndseed /var/db/entropy-file; vesa on; boot -s
  menu=Drop to boot prompt: vesa on; prompt
  default=1
  timeout=5
  clear=1

Set up system user su privileges:

  # pkgin install priv
  # cat <<EOF > /usr/pkg/etc/rnkn
  0:root:0100000
  # cd /usr/pkg/bin
  # ln -s priv su-root
  # passwd root

Set up mail aliases:

  # cat <<EOF >> /etc/mail/aliases
  root: rnkn@rnkn.xyz
  mayor: support@blip.town

Set up bliptown user and _pubkeys.txt:

  # useradd -m bliptown
  # mkdir -p /home/bliptown/users/rnkn/
  # cat <<EOF > /home/bliptown/users/rnkn/_pubkeys.txt
  ssh-ed25519 AAAA... rnkn@sevastopol

Secure SSH:

  # cat <<EOF > /etc/ssh/sshd_config
  PermitRootLogin no
  StrictModes no
  DenyUsers demo
  AuthorizedKeysFile /home/bliptown/users/%u/_pubkeys.txt
  PasswordAuthentication no
  UsePAM no
  DenyUsers demo
  ForceCommand /usr/local/www/bliptown/bin/bliptown-dispatch.sh
  Match User bliptown
    AuthorizedKeysFile .ssh/authorized_keys
    ForceCommand none
  Match Group wheel
    ForceCommand none
  # service sshd reload

=head2 Configure Networking

Set up IPv6:

  # cat <<EOF > /etc/ifconfig.vioif0
  inet6 2a01:4f8:1c19:6498::1/64
  up
  # cat <<EOF >> /etc/rc.conf
  defaultroute6="fe80::1%vioif0"
  # service network restart

=head2 Package Installation

Install required packages:

  # pkgin install curl git-base git-docs jq libffi libmaxminddb md4c \
	mksh monit msmtp nano nginx perl p5-Carton pkgconf rlwrap rsync sqlite3 \
	sysupgrade tree uacme

=head2 Installation

Install Bliptown app:

  # mkdir -p /usr/local/www/bliptown
  # chown -R bliptown /usr/local/www/bliptown
  $ cd /usr/local/www/bliptown
  $ git clone /home/rnkn/git/bliptown.git .
  $ cd bliptown
  $ cp .envrc.def $HOME/.envrc

Add environemtn to F<.envrc>.

  $ cd /usr/local/www/bliptown
  $ carton install --deployment

  # cd etc
  # cp hourly.local daily.local weekly.local \
    inetd.conf npf.conf blocklistd.conf newsyslog.conf usermgmt.conf \
	gitignore /etc/
  # cp monitrc /usr/pkg/etc/monit/
  # cp msmtprc /usr/pkg/etc/
  # umask 0077
  # echo ************* > /etc/msmtp.passwd
  # umask 0022
  # cat syslog.conf >> /etc/syslog.conf
  local0.*  /var/log/bliptown/daemon.log
  local1.<=info  /var/log/bliptown/info.log
  local1.>=err  /var/log/bliptown/error.log
  local2.info  /var/log/bliptown/visitor.log
  local3.info  /var/log/bliptown/domains.log
  # service syslogd restart
  # cat motd >> /etc/motd
  # cp nginx.conf /usr/pkg/etc/nginx/
  # install -m 555 -o root -g bin rc.d/bliptown /etc/rc.d/

=head2 Services

Start required services:

  # echo inetd=YES >> /etc/rc.conf
  # echo inetd_env="PATH=/usr/pkg/bin:/usr/pkg/sbin:/bin:/sbin:/usr/bin:/usr/sbin" >> /etc/rc.conf
  # echo npf=YES >> /etc/rc.conf
  # echo blocklistd=YES >> /etc/rc.conf
  # echo nginx=YES >> /etc/rc.conf
  # echo bliptown=YES >> /etc/rc.conf
  # echo monit=YES >> /etc/rc.conf
  # echo fetch_pkg_vulnerabilities=YES >> /etc/daily.conf
  # mkdir -p /var/log/bliptown
  # chown -R bliptown /var/log/bliptown
  # service nginx start
  # service bliptown start

=head2 SSL

  # umask 0037
  # mkdir -p /etc/ssl/private
  # chown -R root:nginx /etc/ssl/private
  # cat <<EOF > /etc/ssl/private/porkbun-keys.json
  {
    "apikey": "...",
    "secretapikey": "..."
  }
  # uacme -c /etc/ssl new support@blip.town

=head2 Periodic Scripts

Run periodic scripts:

  # sh /etc/hourly.local
  # sh /etc/daily.local
  # sh /etc/weekly.local
  # crontab -e
  0 * * * * /bin/sh /etc/hourly.local
  */10 * * * * /usr/local/www/bliptown/bin/update-certs.sh 2>&1 | /usr/bin/logger -t bliptown -p local3.info

=head2 Set up GeoLite2

  # crontab -l | head -2
  MAXMIND_ID=...
  MAXMIND_KEY=..._mmk

=head1 COPYRIGHT & LICENSE

Copyright (C) 2025-2026, Paul W. Rankin

This program is free software, you can redistribute it and/or modify
it under the terms of the Artistic License version 2.0.

=cut
