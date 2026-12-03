package Bliptown::Model::CustomerPortal;
use Mojo::Base -base;
use Mojo::UserAgent;

has 'util';

my $ua = Mojo::UserAgent->new;

sub create_customer_portal {
	my ($self, $args) = @_;
	my $customer_id = $args->{customer_id};
	my $key = $ENV{BLIPTOWN_PADDLE_API_KEY};
	my $url = $self->util->create_paddle_url("/customers/$customer_id/portal-sessions");

	my $tx = $ua->post($url, {
		'Authorization' => "Bearer $key"
	});

	my $res = $tx->res->json;
	return $res;
}

return 1;
