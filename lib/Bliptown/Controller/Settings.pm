package Bliptown::Controller::Settings;
use Mojo::Base 'Mojolicious::Controller';

sub list_settings {
	my $c = shift;
	my $username = $c->session('username');
	return unless $username;
	my $user_rec = $c->user->read_user({
		key => 'username',
		username => $username
	});

	my $email = $user_rec->{email};
	return $c->reply->exception("User $username email not found")
		unless $email;

	my $customer_id = $user_rec->{customer_id} // '';
	unless ($customer_id) {
		return $c->reply->exception("User $username customer_id not found");
	}

	$c->stash(
		page_title => 'Settings',
		template => 'settings',
		username => $username,
		email => $email,
		customer_id => $customer_id,
	);
	return $c->render;
}

sub save_settings {
	my $c = shift;
	my $username = $c->session('username');
	return unless $username;
	my $user_rec = $c->user->read_user({
		key => 'username',
		username => $username
	});
	my $params = $c->req->params->to_hash;

	$c->user->update_user({ username => $username, %$params });

	$c->flash(info => "Settings saved");
	return $c->redirect_to($c->url_for('list_settings'));
}

return 1;
