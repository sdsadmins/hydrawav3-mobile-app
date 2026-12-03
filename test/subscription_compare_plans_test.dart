import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/payments/domain/plan_model.dart';
import 'package:hydrawav3/features/settings/presentation/screens/subscription_screen.dart';

void main() {
  // What GET /products/subscriptions returned on test + live (2026-12-03):
  // three "Free" products plus the paid ones.
  const products = [
    Product(id: 'f1', name: 'Free'),
    Product(id: 'f2', name: 'Free'),
    Product(id: 'sports', name: 'Sports'),
    Product(id: 'f3', name: 'Free'),
    Product(id: 'ind', name: 'Individual'),
  ];

  List<String?> ids(List<Product> list) => [for (final p in list) p.id];

  SubscriptionPlan plan(String name, {String? productId}) =>
      SubscriptionPlan.fromJson({'planName': name, 'productId': productId});

  test('paid org sees no Free card', () {
    expect(ids(comparePlanProducts(products, plan('Sports', productId: 'sports'))),
        ['sports', 'ind']);
  });

  test('no plan loaded yet: no Free card', () {
    expect(ids(comparePlanProducts(products, null)), ['sports', 'ind']);
  });

  test('free org sees exactly one Free card: the one it is on', () {
    expect(ids(comparePlanProducts(products, plan('Free', productId: 'f3'))),
        ['f3', 'sports', 'ind']);
  });

  test('free org with an unknown product id still sees one Free card', () {
    expect(ids(comparePlanProducts(products, plan('Free'))),
        ['f1', 'sports', 'ind']);
  });

  test('only Free products: list is kept', () {
    const onlyFree = [Product(id: 'f1', name: 'Free')];
    expect(ids(comparePlanProducts(onlyFree, null)), ['f1']);
  });
}
