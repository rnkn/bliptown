package Bliptown::Controller::Users;
use Mojo::Base 'Mojolicious::Controller';
use Mojo::File qw(path);

sub user_join {
	my $c = shift;
	return $c->reply->not_found unless $ENV{BLIPTOWN_ENABLE_USER_JOIN};

	my $username = $c->param('username') || '';
	my $email = $c->param('email') || '';
	my $redirect = $c->param('back_to') || '/';

	my $v = $c->validation;
	my $username_ok = $v->required('username')->like(q/^[a-zA-Z][a-zA-Z0-9_-]*$/)->size(1,31)->param;
	my $email_ok = $v->required('email')->like(q/^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/)->size(1,254)->param;

	unless ($username_ok && $email_ok) {
		$c->flash(info => 'Invalid credentials');
		return $c->redirect_to($redirect);
	}

	my $user_rec = $c->user->read_user({ key => 'username', username => $username });
	if ($user_rec) {
		$c->flash(info => 'Username already in use');
		return $c->redirect_to($redirect);
	}

	my $ok = $c->user->create_user({
		username => $username,
		pending_email => $email,
	});
	return $c->reply->exception("Failed to create user in database: $username")
		unless $ok;

	return $c->generate_login;
}

sub delete_account {
	my $c = shift;
	my $username = $c->session('username');
	return $c->reply->not_found unless $username;
	my $confirm = $c->param('confirm');
	return $c->reply->not_found unless $confirm;

	unless ($confirm eq "rm -rf $username") {
		$c->flash(info => "Invalid confirmation");
		return $c->redirect_to('list_settings');
	}

	my $res = $c->ipc->send_message({
		command => 'user_delete',
		system_user => 'root',
		username => $username,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->info($res->{info});

	my $ok = $c->user->delete_user({
		key => 'username',
		username => $username,
	});
	return $c->reply->exception("Failed to delete user from database: $username") unless $ok;

	$c->session(expires => 1);
	return $c->render(
		format => 'txt',
		text => 'Your account has been deleted. Sorry to see you go!'
	);
}

sub generate_login {
	my $c = shift;
	my $username = $c->param('username');
	my $redirect = $c->param('back_to') || '/';
	unless ($username) {
		return $c->render(
			status => 403,
			format => 'txt',
			text => '403 Forbidden: sorry, this page requires a username.'
		);
	}

	if ($username eq 'demo') {
		$c->session(username => 'demo');
		return $c->redirect_to($redirect);
	}

	my $user_rec = $c->user->read_user({
		key => 'username',
		username => $username,
	});

	unless ($user_rec) {
		return $c->render(
			status => 404,
			format => 'txt',
			text => '404 Not Found: user not found.',
		);
	}

	my @recent = $c->token->read_recent_login_tokens({
		username => $username
	})->each;

	if (scalar @recent >= 3) {
		return $c->render(
			status => 429,
			format => 'txt',
			text => '429 Too Many Requests: too many login attempts for that user, please try again in a moment.'
		);
	}

	my $email = $user_rec->{pending_email} || $user_rec->{email};
	return $c->reply->exception("No email associated with username $username") unless $email;

	my @custom_domains = $c->get_user_custom_domains($username);
	my $custom_domain = $custom_domains[0] if @custom_domains;

	$c->email->send_magic_link({
		username => $username,
		email => $email,
		custom_domain => $custom_domain,
	});
	return $c->render(
		format => 'txt',
		text => 'Check your email for a login link. You can now close this window.',
	);
}

sub user_auth {
	my $c = shift;
	my $token = $c->param('token') // '';
	my $redirect = $c->param('back_to') // '/';

	my $host = $c->req->url->to_abs->host;
	return unless $host;

	my $token_rec = $c->token->read_login_token({ token => $token });

	unless ($token_rec) {
		return $c->render(
			status => 403,
			format => 'txt',
			text => '403 Forbidden: sorry, that token is invalid or expired.',
		);
	}

	my $username = $token_rec->{username};

	my $user_rec = $c->user->read_user({
		key => 'username',
		username => $username,
	});

	my $custom_domain = $token_rec->{custom_domain};

	if (my $pending_email = $user_rec->{pending_email}) {
		$c->user->update_user({
			username => $username,
			pending_email => undef,
			email => $pending_email,
		});
	}

	unless ($c->get_user_path($username)) {
		my $res = $c->ipc->send_message({
			command => 'user_add',
			system_user => 'root',
			username => $username,
		});
		return $c->reply->exception($res->{error}) if $res->{error};
		$c->log->debug($res->{info});
	}

	my $next_host;
	if ($custom_domain) {
		if ($host eq $custom_domain) {
			$c->token->delete_login_token({ token => $token });
			return $c->redirect_to($redirect)
				unless grep { $_ eq $custom_domain } $c->get_user_custom_domains($username);
			$c->session(expiration => 30 * 24 * 60 * 60, username => $username);
			return $c->redirect_to($redirect);
		}
		else {
		$c->session(expiration => 30 * 24 * 60 * 60, username => $username);
		$next_host = $host eq "$username.$ENV{BLIPTOWN_DOMAIN}" ?
			$custom_domain : "$username.$ENV{BLIPTOWN_DOMAIN}";
		}
	}
	elsif ($host eq "$username.$ENV{BLIPTOWN_DOMAIN}") {
		$c->token->delete_login_token({ token => $token });
		$c->session(expiration => 30 * 24 * 60 * 60, username => $username);
		return $c->redirect_to($redirect);
	}
	else {
		$c->session(expiration => 30 * 24 * 60 * 60, username => $username);
		$next_host = "$username.$ENV{BLIPTOWN_DOMAIN}";
	}

	my %query;
	$query{token} = $token if $token;
	$query{back_to} = $redirect if $redirect;

	my $url = $c->util->create_bliptown_url({
		host => $next_host,
		path => $c->url_for('user_auth'),
		query => \%query,
	});
	return $c->redirect_to($url);
}

sub generate_logout {
	my $c = shift;
	my $username = $c->session('username');
	return $c->redirect_to('/') unless $username;

	$c->session(expires => 1);

	my @custom_domains = $c->get_user_custom_domains($username);
	my $host = @custom_domains ? $custom_domains[0] : "$username.$ENV{BLIPTOWN_DOMAIN}";

	my $url = $c->util->create_bliptown_url({
		host => $host,
		path => $c->url_for('user_logout'),
	});

	return $c->redirect_to($url);
}

sub user_logout {
	my $c = shift;

	my $host = $c->req->url->to_abs->host;
	return $c->redirect_to('/') unless $host;

	my $username = $c->session('username') || $c->get_req_username;
	return $c->redirect_to('/') unless $username;

	$c->session(expires => 1);

	my $next_host;
	if ($host ne "$username.$ENV{BLIPTOWN_DOMAIN}" && $host ne $ENV{BLIPTOWN_DOMAIN}) {
		$next_host = "$username.$ENV{BLIPTOWN_DOMAIN}";
	}
	elsif ($host eq "$username.$ENV{BLIPTOWN_DOMAIN}") {
		$next_host = $ENV{BLIPTOWN_DOMAIN};
	}
	else {
		return $c->redirect_to('/');
	}

	my $url = $c->util->create_bliptown_url({
		host => $next_host,
		path => $c->url_for('user_logout'),
	});
	return $c->redirect_to($url);
}

return 1;
