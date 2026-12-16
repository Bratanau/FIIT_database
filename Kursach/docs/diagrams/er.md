# ER-диаграмма

```mermaid
erDiagram
    categories o|--o{ categories : parent
    categories ||--o{ products : groups
    customers ||--o| customer_profiles : has
    customers ||--o{ customer_addresses : has
    customers ||--o{ orders : places
    customer_addresses o|--o{ orders : reference
    products ||--o| inventory : balance
    products ||--o{ order_items : sold_as
    orders ||--o{ order_items : contains
    orders ||--o| payments : paid_by
    orders ||--o| shipments : fulfilled_by
    products ||--o{ inventory_movements : tracks
    orders o|--o{ inventory_movements : causes
```

`audit_log` хранит события отдельно от операционной модели. `benchmark.order_facts` используется только для эксперимента.

**Ключи и зависимости.** Идентификатор клиента определяет контакты и статус, идентификатор адреса — реквизиты адреса и владельца, SKU и идентификатор товара — данные товара, идентификатор заказа — его покупателя, даты и статус. Ключ позиции — пара `(order_id, product_id)`, от которой зависят количество и сохранённые условия продажи. У платежа и отправления `order_id` уникален, у профиля и остатка FK совпадает с PK. Справочники категорий и клиентов не копируются в строки продаж.

Текущие адрес и цена могут изменяться. Снимок адреса, цена и скидка на момент покупки относятся к исторической операции. Хранимый итог заказа является сознательной денормализацией: его поддерживает триггер, а позиции после вставки нельзя переписать. Политика FK сохраняет историю заказов, разрешая удалить исходный адрес с обнулением его ссылки и сохранением текста доставки. Записи профиля и адресов зависят от клиента и удаляются каскадно, если самого клиента можно удалить.
