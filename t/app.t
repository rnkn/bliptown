use Mojo::Base -strict;
use Mojo::File qw(path curfile tempdir);
use Mojo::Cookie::Response;
use Mojo::URL;
use Mojo::UserAgent::CookieJar;
use lib curfile->dirname->sibling('lib'), curfile->sibling('lib');
use Test::More;
use Test::Mojo;

use BliptownTest qw(create_test create_app CSRF_TOKEN);

use_ok qw(Bliptown);

my $t		= create_test;
my $app		= create_app;

$ENV{BLIPTOWN_DATA_HOME} = tempdir->realpath;

my $username = 'testuser';
my $user_path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username)->make_path;
my $user_domain = "$username.$ENV{BLIPTOWN_DOMAIN}";
my $custom_domain = 'example.com';
my $alt_custom_domain = 'alt.example.com';

$user_path->child('index.md')->spew("# Home");

my $domains_path = path($ENV{BLIPTOWN_DATA_HOME}, 'domains')->make_path;
symlink $user_path, $domains_path->child($custom_domain) or die $!;
symlink $user_path, $domains_path->child($alt_custom_domain) or die $!;

my $session_username;
$app->hook(before_dispatch => sub {
	my $c = shift;
	$c->session(username => $session_username);
	return 1;
});

my $stash;
$app->hook(after_dispatch => sub {
	my $c = shift;
	$stash = $c->stash;
	return 1;
});

subtest 'app secrets are defined' => sub {
	ok defined($app->secrets->[0]) && defined($app->secrets->[1]),
		'app secrets must be defined';
};

subtest 'oversized request is rejected' => sub {
	my $default_request_size = $app->max_request_size;
	$app->max_request_size(1024);

	(my $raw = <<"EOF") =~ s/\n/\r\n/g;
POST /_upload HTTP/1.1
Host: $user_domain
Content-Length: 4096
EOF
	$raw .= '0' x 4096;

	my $tx = $app->build_tx;
	$tx->req->parse($raw);

	my $err = $tx->error;
	like $err->{message}, qr/message size exceeded/;
		
	$app->max_request_size($default_request_size);
};

subtest 'app creates database' => sub {
	my $db_ok = $app->db->query('SELECT 1')->hash->{1};
	ok $db_ok, 'database query returns 1';
};

subtest 'app migrates database to current schema' => sub {
	my $schema = $app->db->select('mojo_migrations', 'version')->array->[0];
	is $schema, $ENV{BLIPTOWN_DB_SCHEMA}, 'database is current schema';
};

subtest 'get_req_user_path returns user path' => sub {
	my $tx = $app->build_tx;
	my $url = Mojo::URL->new;
	$url->host($user_domain);
	$tx->req->url($url);
	my $res = $app->build_controller($tx)->get_req_user_path;

	is $res, $user_path, 'get_req_user_path returns user path for user domain';

	$url->host($custom_domain);
	$tx->req->url($url);
	$res = $app->build_controller($tx)->get_req_user_path;

	is $res, $user_path, 'get_req_user_path returns user path for custom domain';
};

subtest 'get_cur_user_path returns user path' => sub {
	my $tx = $app->build_tx;
	my $c = $app->build_controller($tx);
	$c->session(username => $username);
	my $res = $c->get_cur_user_path;

	is $res, $user_path, 'get_cur_user_path returns user path';
};

my $domains = join "\n", ($custom_domain, $alt_custom_domain);
$user_path->child('_domains.txt')->spew($domains);

subtest 'get_user_custom_domains returns domains' => sub {
	my @domains = $app->get_user_custom_domains($username);

	is $domains[0], $custom_domain, 'get_user_custom_domains returns primary domain';
	is $domains[1], $alt_custom_domain, 'get_user_custom_domains returns alternate domain';
};

$user_path->child('_prettydate.txt')->spew('iso');

subtest 'get_user_prettydate_fmt returns format' => sub {
	my $res = $app->get_user_prettydate_fmt($username);

	is $res, $app->config->{prettydate_fmts}->{'iso'};
};

$user_path->child('foo.md')->touch;
$user_path->child('bar.txt')->touch;
$user_path->child('baz')->make_path;
$user_path->child('baz')->child('index.md')->touch;
$user_path->child('qux')->make_path;
$user_path->child('qux')->child('index.html')->touch;

subtest 'get_file returns path' => sub {
	my $tx = $app->build_tx;
	my $url = Mojo::URL->new;
	$url->host($user_domain);
	$tx->req->url($url);
	my $c = $app->build_controller($tx);
	my $path = $c->get_file('foo.md');
	my $path_ext = $c->get_file('bar');
	my $path_index_md = $c->get_file('baz');
	my $path_index_html = $c->get_file('qux');

	is $path, path($user_path, 'foo.md'), 'get_file returns file with extension';
	is $path_ext, path($user_path, 'bar.txt'), 'get_file returns file without extension';
	is $path_index_md, path($user_path, 'baz', 'index.md'), 'get_file returns Markdown index file without filename';
	is $path_index_html, path($user_path, 'qux', 'index.html'), 'get_file returns HTML index file without filename';
};

subtest 'control characters in path rejected' => sub {
	$t->get_ok('/page%00name' => { Host => $user_domain })
		->status_is(400);
	$t->get_ok('/page%0Aname' => { Host => $user_domain })
		->status_is(400);
};

$user_path->child('pic.jpg')->touch;

subtest 'cdn-origin serves files with long cache' => sub {
	$session_username = undef;
	$t->get_ok("/$username/pic.jpg" => { Host => "cdn-origin.$ENV{BLIPTOWN_DOMAIN}" })
		->status_is(200)
		->header_like('Cache-Control' => qr/max-age=31536000/);
};

subtest 'after_dispatch sets CSP header' => sub {
	$t->get_ok('/nonexistent' => { Host => $user_domain })
		->status_is(404)
		->header_is('Content-Security-Policy' => $app->config->{csp_default});

	$t->get_ok('/' => { Host => $user_domain })
		->status_is(200)
		->header_is('Content-Security-Policy' => $app->config->{csp_pages});
};

subtest 'my_site redirect' => sub {
	$session_username = undef;
	$t->get_ok($app->url_for('my_site'))->status_is(302)
		->header_is('Location' => '/');

	$session_username = $username;
	$t->get_ok($app->url_for('my_site'))->status_is(302)
		->header_like('Location' => qr/$custom_domain/);
};

subtest 'validation requires CSRF token on other than GET' => sub {
	$session_username = $username;
	$t->post_ok($app->url_for('save_settings') => { Host => $user_domain })
		->status_is(403)
		->content_like(qr/bad or missing CSRF token/);

	$t->post_ok($app->url_for('save_settings') => { Host => $user_domain } => form => {
		csrf_token	=> 'a' x 40 . 'b' x 40,
	})->status_is(403)
		->content_like(qr/bad or missing CSRF token/);
};

subtest 'protected routes reject anonymous and non-owners' => sub {
	$session_username = undef;
	$t->get_ok($app->url_for('list_settings') => { Host => $user_domain })
		->status_is(403)
		->content_like(qr/requires a login/);

	$session_username = 'stranger';
	$t->get_ok($app->url_for('list_settings') => { Host => $user_domain })
		->status_is(403)
		->content_like(qr/requires a login/);
};

subtest 'private routes add private prefix' => sub {
	$session_username = 'testuser';
	$t->get_ok($app->url_for('render_private_page', catchall => 'foo') => { Host => $user_domain })
		->status_is(302);
	is $stash->{prefix}, 'private', 'private route has prefix';
};

done_testing;
