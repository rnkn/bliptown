package Bliptown::Model::Subscription;
use Mojo::Base -base;
use List::Util qw(all);

has 'db';

sub create_subscription {
	my ($self, $args) = @_;
	return unless all { $args->{$_} } qw(subscription_id customer_id price_id status updated_at);

	my $subscription = $self->read_subscription({
		subscription_id => $args->{subscription_id},
	});
	return if $subscription;

	my $scheduled_change_at = [ 'datetime(?)', $args->{scheduled_change_at} ];
	my $updated_at = [ 'datetime(?)', $args->{updated_at} ];

	my $ok = $self->db->insert(
		'subscriptions', {
			subscription_id => $args->{subscription_id},
			customer_id => $args->{customer_id},
			price_id => $args->{price_id},
			status => $args->{status},
			scheduled_change_at => \$scheduled_change_at,
			updated_at => \$updated_at,
		}
	);
	warn unless $ok;
	return $ok;
}

sub read_subscription {
	my ($self, $args) = @_;
	my $subscription_rec = $self->db->select(
		'subscriptions', undef, { subscription_id => $args->{subscription_id} }
	)->hash;
	return unless $subscription_rec;

	for my $key (keys %{$subscription_rec}) {
		$subscription_rec->{$key} = undef if $subscription_rec->{$key} && $subscription_rec->{$key} eq 'NULL';
	}

	return $subscription_rec;
}

sub update_subscription {
	my ($self, $args) = @_;

	my $scheduled_change_at = [ 'datetime(?)', $args->{scheduled_change_at} ];
	my $updated_at = [ 'datetime(?)', $args->{updated_at} ];

	my $ok = $self->db->update(
		'subscriptions', {
			subscription_id => $args->{subscription_id},
			customer_id => $args->{customer_id},
			status => $args->{status},
			scheduled_change_at => \$scheduled_change_at,
			updated_at => \$updated_at,
		}
	);
	warn unless $ok;
	return $ok;
}

sub delete_subscription {
	my ($self, $args) = @_;
	my $subscription_id = $args->{subscription_id} or return;
	my $ok = $self->db->delete('subscriptions', { subscription_id => $subscription_id });
	return 1 if $ok;
}

return 1;
