package Bliptown::Controller::Webhooks;
use Mojo::Base 'Mojolicious::Controller';
use Mojo::JSON qw(decode_json);
use List::Util qw(all);

sub handle_webhook {
	my $c = shift;
	my $sig = $c->tx->req->headers->header('Paddle-Signature');
	my $json = $c->tx->req->body;
	my $data = decode_json $json;

	return $c->render(
		status => 400,
		format => 'txt',
		text => '400 Invalid Request: missing Paddle-Signature header.'
	) unless $sig;

	my $sig_check = $c->webhook->verify_signature({
		request => $json,
		signature => $sig,
	});

	return $c->render(
		status => 401,
		format => 'txt',
		text => '401 Unauthorized: computed signature does not match Paddle signature.'
	) unless $sig_check;

	return $c->render(
		status => 400,
		format => 'txt',
		text => '400 Invalid Request: malformed request body.'
	) unless $data->{event_type};

	my $ok;

	if ($c->param('hook') eq 'subscription') {
		if ($data->{event_type} eq 'customer.created' || $data->{event_type} eq 'customer.updated') {

			my $customer = $data->{data};
			return $c->reply->exception('Customer data incomplete')
				unless all { $customer->{$_} } qw(id email);

			my $user_rec = $c->user->read_user({
				key => 'email',
				email => $customer->{email},
			});
			return $c->reply->exception('User not found in database') unless $user_rec;

			my $username = $user_rec->{username};

			$ok = $c->user->update_user({
				username => $username,
				customer_id => $customer->{id},
			});
		}

		if ($data->{event_type} eq 'subscription.created') {

			my $subscription = $data->{data};
			return $c->reply->exception('Subscription data incomplete')
				unless all { $subscription->{$_} } qw(id customer_id status updated_at);

			$ok = $c->subscription->create_subscription({
				subscription_id => $subscription->{id},
				customer_id => $subscription->{customer_id},
				status => $subscription->{status},
				updated_at => $subscription->{updated_at},
			});
		}

		if ($data->{event_type} eq 'subscription.updated') {

			my $subscription = $data->{data};
			return $c->reply->exception('Subscription data incomplete')
				unless all { $subscription->{$_} } qw(id customer_id status updated_at);

			my $scheduled_change =  $subscription->{scheduled_change};
			my ($scheduled_change_at, $scheduled_change_action);

			if (defined $scheduled_change && ref $scheduled_change eq 'HASH') {
				$scheduled_change_at = $scheduled_change->{effective_at};
				$scheduled_change_action = $scheduled_change->{action};
			}

			$ok = $c->subscription->update_subscription({
				subscription_id => $subscription->{id},
				customer_id => $subscription->{customer_id},
				status => $subscription->{status},
				scheduled_change_at => $scheduled_change_at,
				scheduled_change_action => $scheduled_change_action,
				updated_at => $subscription->{updated_at},
			});
		}
	}

	return $c->reply->exception('An unknown error occurred in webhook') unless $ok;
	return $c->render(
		status	=> 200,
		format	=> 'txt',
		text	=> '200 OK.'
	);
}

return 1;
