package Bliptown::Model::Token;
use Mojo::Base -base;
use Mojo::Util qw(generate_secret);

has 'db';

sub create_login_token {
	my ($self, $args)	= @_;
	my $username		= $args->{username} or return;
	my $custom_domain	= $args->{custom_domain} // '';
	my $token			= substr(generate_secret, 0, 40);

	my $ok = $self->db->insert(
		'login_tokens', {
			username => $username,
			token => $token,
			custom_domain => $custom_domain,
		}
	);
	return $token if $ok;
}

sub read_login_token {
	my ($self, $args) = @_;
	my $token = $args->{token} or return;

	my %where = (
		token => $token,
		created_at => { '>', \"datetime('now', '-5 minutes')" }
	);
	my $token_rec = $self->db->select(
		'login_tokens', undef, \%where
	)->hash;
	return $token_rec if $token_rec;
}

sub read_recent_login_tokens {
	my ($self, $args) = @_;
	my $username = $args->{username} or return;

	my %where = (
		username => $username,
		created_at => { '>', "datetime('now', '-5 minutes')" }
	);
	my $token_recs = $self->db->select(
		'login_tokens', [ 'token' ], \%where,
	)->hashes;

	return $token_recs if $token_recs;
}

sub delete_login_token {
	my ($self, $args) = @_;
	my $token = $args->{token} or return;
	my $ok = $self->db->delete(
		'login_tokens', { token => $token }
	);
	return 1 if $ok;
}

return 1;
