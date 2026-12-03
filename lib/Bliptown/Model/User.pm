package Bliptown::Model::User;
use Mojo::Base -base;
use List::Util qw(all);

has 'db';

sub create_user {
	my ($self, $args) = @_;
	return unless all { $args->{$_} } qw(username pending_email);

	my $ok = $self->db->insert(
		'users', {
			username => $args->{username},
			pending_email => $args->{pending_email},
		}
	);
	warn unless $ok;
	return $ok;
}

sub read_user {
	my ($self, $args) = @_;
	my $key = $args->{key} or return;
	return unless $args->{$key};

	my $user_rec = $self->db->select(
		['users', [-left => 'subscriptions', customer_id => 'customer_id']],
		undef, { $key => $args->{$key} }
	)->hash;
	return unless $user_rec;

	for my $key (keys %{$user_rec}) {
		$user_rec->{$key} = undef if $user_rec->{$key} && $user_rec->{$key} eq 'NULL';
	}

	return $user_rec;
}

sub update_user {
	my ($self, $args) = @_;
	my $username = $args->{username} or return;

	my %values;
	my %keys_null		= map { $_ => 1 } qw(email pending_email);
	my %keys_not_null	= map { $_ => 1 } qw(customer_id);
	my %keys_int		= map { $_ => 1 } qw();

	foreach my $key (keys %$args) {
		if ($keys_null{$key}) {
			my $v = $args->{$key} || undef;
			$values{$key} = $v;
		}
		elsif ($keys_not_null{$key}) {
			my $v = $args->{$key};
			$values{$key} = $v if $v;
		}
		elsif ($keys_int{$key}) {
			my $v = $args->{$key} // 0;
			$values{$key} = $v;
		}
	};

	if (%values) {
		my $ok = $self->db->update('users', \%values, { username => $username });
		warn unless $ok;
	}
	return 1;
}

sub delete_user {
	my ($self, $args) = @_;
	my $username = $args->{username} or return;
	my $ok = $self->db->delete('users', { username => $username });
	return 1 if $ok;
}

return 1;
