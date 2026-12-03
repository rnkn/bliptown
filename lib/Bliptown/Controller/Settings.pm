package Bliptown::Controller::Settings;
use Mojo::Base 'Mojolicious::Controller';

sub list_settings {
	my $c = shift;
	my $username = $c->session('username');
	return $c->reply->not_found unless $username;
	my $user_rec = $c->get_user_rec;

	my $email = $user_rec->{pending_email} || $user_rec->{email};
	return $c->reply->exception("User $username email not found")
		unless $email;

	my $subscription_status = $user_rec->{status};
	my $customer_id = $user_rec->{customer_id};

	$c->stash(
		page_title => 'Settings',
		template => 'settings',
		paddle => 1,
		paddle_price_id => $ENV{BLIPTOWN_PADDLE_PRICE_ID},
		csp => $c->app->config->{csp_paddle},
		username => $username,
		email => $email,
		customer_id => $customer_id,
		subscription_status => $subscription_status,
	);
	return $c->render;
}

sub save_settings {
	my $c = shift;
	my $username = $c->session('username') or return;
	my $params = $c->req->params->to_hash;

	my $email = $c->get_user_rec->{email};
	my @custom_domains = $c->get_user_custom_domains($username);
	my $custom_domain = $custom_domains[0] if @custom_domains;
	my $pending_email = $params->{pending_email};

	$c->user->update_user({ username => $username, %$params });

	if ($email ne $pending_email) {
		$c->email->send_magic_link({
			username => $username,
			email => $pending_email,
			custom_domain => $custom_domain,
		});
		return $c->render(
			format => 'txt',
			text => 'Check your email for a login link. You can now close this window.',
		);
	}

	$c->flash(info => "Settings saved");
	return $c->redirect_to($c->url_for('list_settings'));
}

sub new_customer_portal {
	my $c = shift;
	my $customer_id = $c->param('customer_id');
	return $c->reply->not_found unless $customer_id;

	my $portal_session = $c->customer_portal->create_customer_portal({
		customer_id => $customer_id
	});
	return $c->reply->exception("Cannot create customer portal session for customer_id $customer_id")
		unless $portal_session;

	my $url = $portal_session->{data}->{urls}->{general}->{overview};
	return $c->reply->exception("Cannot create customer portal session URL for customer_id $customer_id")
		unless $url;

	return $c->redirect_to($url);
}

return 1;
