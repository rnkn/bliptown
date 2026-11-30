use Mojo::Base -strict;
use Mojo::File qw(curfile);
use lib curfile->dirname->sibling('lib'), curfile->sibling('lib');
use Test::More;

use BliptownTest;

my $util	= Bliptown::Model::Util->new;
my $dns		= Bliptown::Model::DNS->new(
	util => $util,
);

my $username		= 'rnkn';
my $domain			= 'rnkn.xyz';

subtest 'check_domain_txt' => sub {
	ok $dns->check_domain_txt($domain, $username), 'check_domain_txt validates rnkn.xyz';
	ok ! $dns->check_domain_txt('example.com', $username), 'check_domain_txt incorrect domain';
	ok ! $dns->check_domain_txt($domain, 'incorrect'), 'check_domain_txt incorrect username';
};

done_testing;
