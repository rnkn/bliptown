use Mojo::Base -strict;
use Mojo::File qw(path curfile tempdir);
use lib curfile->dirname->sibling('lib'), curfile->sibling('lib');
use Test::More;
use Test::Mojo;

use BliptownTest qw(create_test create_app CSRF_TOKEN);

use_ok qw(Bliptown::Controller::Settings);

my $t			= create_test;
my $app			= create_app;
my $messages	= $app->log->capture('debug');

my $util		= Bliptown::Model::Util->new;
my $user		= Bliptown::Model::User->new(
	db => $app->db,
);

$ENV{BLIPTOWN_DATA_HOME} = tempdir->realpath;

my $username	= 'testuser';
my $email		= 'testuser@example.com';
my $user_home	= path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username)->make_path;
my $user_domain = "$username.$ENV{BLIPTOWN_DOMAIN}";

$app->hook(before_dispatch => sub {
	my $c = shift;
	my $user_rec = $user->read_user({ key => 'username', username => $username});
	$c->session(username => $username) if $user_rec;
	return 1;
});

$t->get_ok($app->url_for('list_settings') => { Host => $user_domain })->status_is(200)
	->attr_is('input#username', 'value', $username)
	->attr_is('input#email', 'value', $email);

$t->post_ok($app->url_for('save_settings') => { Host => $user_domain } => form => {
	csrf_token	=> CSRF_TOKEN,
	email => 'newemail@mydomain.org',
})->status_is(302);

$t->get_ok($app->url_for('list_settings') => { Host => $user_domain })->status_is(200)
	->attr_is('input#email', 'value', 'newemail@mydomain.org');

$t->post_ok($app->url_for('delete_account') => { Host => $user_domain }  => form => {
	csrf_token	=> CSRF_TOKEN,
	confirm => "rm -rf invalid",
})->status_is(302);

$t->get_ok($app->url_for('list_settings') => { Host => $user_domain })->status_is(200)
	->text_is('dialog#toast p', "Invalid confirmation");

$user->update_user({ username => $username, subscription_canceled => 1 });

$t->post_ok($app->url_for('delete_account') => { Host => $user_domain }  => form => {
	csrf_token	=> CSRF_TOKEN,
	confirm => "rm -rf $username",
})->status_is(200)->content_like(qr/Your account has been deleted/);
like $messages, qr{Deleted user: $username};

subtest 'account_delete database' => sub {
	ok ! $user->read_user({ key => 'username', username => $username }), 'account_delete deletes user from database';
};

$t->get_ok($app->url_for('list_settings') => { Host => $user_domain })->status_is(403);

done_testing;
